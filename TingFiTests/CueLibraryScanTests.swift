//
//  CueLibraryScanTests.swift
//  TingFiTests
//
//  CUE 扫描侧：计划（cue 引用的整轨不按单曲入库 + 无 cue 的格式照旧入库）、
//  写库幂等（同 cue 重扫不重复）、cue 改短后剪枝（不留孤儿）。
//

import Foundation
import GRDB
import Testing

@testable import TingFi
struct CueLibraryScanTests {
    private func makeDatabase() throws -> DatabaseManager {
        let manager = DatabaseManager(dbWriter: try DatabaseQueue())
        try manager.createTables()
        return manager
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cue-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let twoTrackCue = """
    PERFORMER "Album Artist"
    TITLE "Cue Album"
    REM GENRE "Rock"
    REM DATE 2001
    FILE "album.flac" WAVE
      TRACK 01 AUDIO
        TITLE "One"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Two"
        INDEX 01 01:30:00
    """

    /// 专辑级 PERFORMER 与每首曲目的 PERFORMER 不同（真机 cue 就是这样）：
    /// 专辑艺人没有任何曲目引用它，只有 album.artist_id / album_artist_link 撑着。
    private static let variousArtistCue = """
    PERFORMER "Various Album Artist"
    TITLE "Cue Album"
    FILE "album.flac" WAVE
      TRACK 01 AUDIO
        TITLE "One"
        PERFORMER "Performer A"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Two"
        PERFORMER "Performer B"
        INDEX 01 01:30:00
    """

    // MARK: - 计划

    @Test("cue + 整轨：整轨进排除集；无 cue 的 ape 照旧入库")
    func planExcludesReferencedWholeFile() throws {
        let root = URL(fileURLWithPath: "/library/Album", isDirectory: true)
        let cueURL = root.appendingPathComponent("album.cue")
        let plan = CueLibraryScanner.makePlan(
            cueFiles: [cueURL],
            enabledExtensions: LibraryAudioFormats.allSupported,
            fileExists: { _ in true },
            readData: { _ in Data(Self.twoTrackCue.utf8) }
        )

        #expect(plan.referencedAudioPaths == ["/library/Album/album.flac"])
        #expect(plan.sheets.count == 1)
        #expect(plan.sheets[0].tracks.count == 2)

        let wholeTrack = root.appendingPathComponent("album.flac")
        let plainApe = root.appendingPathComponent("single.ape")
        let toIndex = CueLibraryScanner.audioFilesToIndex([wholeTrack, plainApe], excluding: plan)
        #expect(toIndex.map(\.lastPathComponent) == ["single.ape"])
    }

    @Test("cue 引用的文件不存在：整条 cue 跳过，不产生排除项")
    func missingReferencedFileDropsSheet() {
        let cueURL = URL(fileURLWithPath: "/library/Album/album.cue")
        let plan = CueLibraryScanner.makePlan(
            cueFiles: [cueURL],
            enabledExtensions: LibraryAudioFormats.allSupported,
            fileExists: { _ in false },
            readData: { _ in Data(Self.twoTrackCue.utf8) }
        )
        #expect(plan.sheets.isEmpty)
        #expect(plan.referencedAudioPaths.isEmpty)
    }

    @Test("格式未启用：cue 条目被跳过（与普通扫描同一份白名单）")
    func disabledExtensionSkipped() {
        let cueURL = URL(fileURLWithPath: "/library/Album/album.cue")
        let plan = CueLibraryScanner.makePlan(
            cueFiles: [cueURL],
            enabledExtensions: ["mp3"],
            fileExists: { _ in true },
            readData: { _ in Data(Self.twoTrackCue.utf8) }
        )
        #expect(plan.sheets.isEmpty)
        #expect(plan.referencedAudioPaths.isEmpty)
    }

    // MARK: - 写库

    @Test("写库：展开为多首虚拟曲目，元数据与偏移来自 cue")
    func indexExpandsVirtualTracks() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("album.flac")
        try Data().write(to: audioURL)
        let cueURL = directory.appendingPathComponent("album.cue")
        try Data(Self.twoTrackCue.utf8).write(to: cueURL)

        let sheet = try CueSheetParser.parse(Self.twoTrackCue)
        let tracks = sheet.tracks.map {
            ResolvedCueTrack(entry: $0, fileURL: audioURL)
        }
        let scan = CueScanSheet(cueURL: cueURL, sheet: sheet, tracks: tracks)

        let manager = try makeDatabase()
        let indexer = CueLibraryIndexer(databaseManager: manager)
        let first = await indexer.index(scan)

        #expect(first.newTracks.count == 2)
        let saved = try manager.getAllTracks().sorted { ($0.trackNo ?? 0) < ($1.trackNo ?? 0) }
        #expect(saved.count == 2)
        #expect(saved[0].title == "One")
        #expect(saved[1].title == "Two")
        #expect(saved[0].startOffset == 0)
        #expect(saved[1].startOffset == 90)
        #expect(saved[0].endOffset == 90)
        #expect(saved[1].endOffset == nil)
        #expect(saved.allSatisfy { $0.cueSourcePath != nil })
        #expect(saved[1].durationMs == nil) // 整轨时长取不到（测试用空文件）→ 末曲时长降级为 nil
    }

    @Test("重扫幂等：同 cue 两次 → 不重复、stableId 不变")
    func rescanIsIdempotent() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("album.flac")
        try Data().write(to: audioURL)
        let cueURL = directory.appendingPathComponent("album.cue")
        try Data(Self.twoTrackCue.utf8).write(to: cueURL)

        let sheet = try CueSheetParser.parse(Self.twoTrackCue)
        let scan = CueScanSheet(
            cueURL: cueURL,
            sheet: sheet,
            tracks: sheet.tracks.map { ResolvedCueTrack(entry: $0, fileURL: audioURL) }
        )
        let manager = try makeDatabase()
        let indexer = CueLibraryIndexer(databaseManager: manager)

        let first = await indexer.index(scan)
        let idsAfterFirst = Set(try manager.getAllTracks().map(\.stableId))
        let second = await indexer.index(scan)
        let idsAfterSecond = Set(try manager.getAllTracks().map(\.stableId))

        #expect(first.newTracks.count == 2)
        #expect(second.newTracks.isEmpty)
        #expect(second.updatedCount == 2)
        #expect(idsAfterFirst == idsAfterSecond)
        #expect(try manager.getAllTracks().count == 2)
    }

    @Test("cue 改短：重扫删掉多余虚拟曲目（不留孤儿）")
    func pruneShrinksToCurrentTracks() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("album.flac")
        try Data().write(to: audioURL)
        let cueURL = directory.appendingPathComponent("album.cue")
        try Data(Self.twoTrackCue.utf8).write(to: cueURL)

        let manager = try makeDatabase()
        let indexer = CueLibraryIndexer(databaseManager: manager)

        let full = try CueSheetParser.parse(Self.twoTrackCue)
        _ = await indexer.index(CueScanSheet(
            cueURL: cueURL,
            sheet: full,
            tracks: full.tracks.map { ResolvedCueTrack(entry: $0, fileURL: audioURL) }
        ))
        #expect(try manager.getAllTracks().count == 2)

        let shortenedText = """
        TITLE "Cue Album"
        FILE "album.flac" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let shortened = try CueSheetParser.parse(shortenedText)
        let result = await indexer.index(CueScanSheet(
            cueURL: cueURL,
            sheet: shortened,
            tracks: shortened.tracks.map { ResolvedCueTrack(entry: $0, fileURL: audioURL) }
        ))

        #expect(result.removedCount == 1)
        let remaining = try manager.getAllTracks()
        #expect(remaining.count == 1)
        #expect(remaining[0].trackNo == 1)
    }

    @Test("写库：cue 专辑落到 album 表，虚拟曲目的 album_id / artist_id 均指向该专辑")
    func indexCreatesAlbumRows() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("album.flac")
        try Data().write(to: audioURL)
        let cueURL = directory.appendingPathComponent("album.cue")
        try Data(Self.variousArtistCue.utf8).write(to: cueURL)

        let sheet = try CueSheetParser.parse(Self.variousArtistCue)
        let scan = CueScanSheet(
            cueURL: cueURL,
            sheet: sheet,
            tracks: sheet.tracks.map { ResolvedCueTrack(entry: $0, fileURL: audioURL) }
        )
        let manager = try makeDatabase()
        let indexer = CueLibraryIndexer(databaseManager: manager)

        _ = await indexer.index(scan)

        // 真机上的顺序：写库之后，扫描收尾 / 下次启动都会跑孤儿清理
        // （LibraryIndexer.postPendingLibraryRefresh / DatabaseManager 启动迁移）。
        try manager.cleanupOrphanedLibraryEntries()

        let albums = try manager.getAllAlbums()
        let cueAlbum = try #require(albums.first { $0.title == "Cue Album" })
        let albumId = try #require(cueAlbum.id)
        #expect(cueAlbum.artistId != nil)

        let saved = try manager.getAllTracks()
        #expect(saved.count == 2)
        for track in saved {
            #expect(track.albumId == albumId)
            #expect(track.artistId != nil)
        }
    }

    @Test("cue 文件被删：deleteCueTracks 清掉整份展开行")
    func deleteCueTracksRemovesAll() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("album.flac")
        try Data().write(to: audioURL)
        let cueURL = directory.appendingPathComponent("album.cue")
        try Data(Self.twoTrackCue.utf8).write(to: cueURL)

        let manager = try makeDatabase()
        let indexer = CueLibraryIndexer(databaseManager: manager)
        let sheet = try CueSheetParser.parse(Self.twoTrackCue)
        _ = await indexer.index(CueScanSheet(
            cueURL: cueURL,
            sheet: sheet,
            tracks: sheet.tracks.map { ResolvedCueTrack(entry: $0, fileURL: audioURL) }
        ))

        let cuePaths = try manager.cueSourcePaths()
        #expect(cuePaths.count == 1)
        let removed = try manager.deleteCueTracks(cueSourcePath: cuePaths[0])
        #expect(removed == 2)
        #expect(try manager.getAllTracks().isEmpty)
    }
}
