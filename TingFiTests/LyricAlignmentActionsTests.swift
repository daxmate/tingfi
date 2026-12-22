//
//  LyricAlignmentActionsTests.swift
//  TingFiTests
//
//  2026-12-09 覆盖率门禁：对齐入口的「回库取权威 Track」必须在单测里可证。
//  真机回归背景：播放页 / 播放队列缓存的是旧快照，startOffset / endOffset 丢失
//  → ASR 拿整张专辑当本曲。这里锁住三条路径：
//    ① 库值与原快照一致（无告警分支）；
//    ② 库值与快照不同（用库值，真机回归路径）；
//    ③ 回库取不到（沿用入参，交给 Service 兜底告警）。
//  fetch 注入闭包，不碰真实数据库。
//

import Foundation
import Testing
@testable import TingFi

@MainActor
struct LyricAlignmentActionsTests {
    private func makeTrack(
        stableId: String = "lyrics-actions-test",
        startOffset: Double? = 100,
        endOffset: Double? = 200,
        durationMs: Int? = 20_000
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: "对齐入口测试",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: durationMs,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "Music/audio.mp3",
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            cueSourcePath: startOffset == nil ? nil : "album.cue",
            cueTrackNo: startOffset == nil ? nil : 1,
            startOffset: startOffset,
            endOffset: endOffset
        )
    }

    @Test("库值与原快照一致：原样采用库里的行")
    func usesLibraryTrackWhenOffsetsMatch() {
        let incoming = makeTrack()
        let fresh = makeTrack()

        let resolved = LyricAlignmentActions.authoritativeTrack(for: incoming) { _ in fresh }

        #expect(resolved == fresh)
        #expect(resolved.startOffset == 100)
    }

    @Test("旧快照缺窗口列：采用库值（真机 2026-12-09 回归路径）")
    func prefersLibraryOffsetsWhenSnapshotStale() {
        var stale = makeTrack(startOffset: nil, endOffset: nil)
        stale.cueSourcePath = "album.cue"
        let fresh = makeTrack(startOffset: 0, endOffset: 237)

        let resolved = LyricAlignmentActions.authoritativeTrack(for: stale) { stableId in
            #expect(stableId == stale.stableId)
            return fresh
        }

        #expect(resolved.startOffset == 0)
        #expect(resolved.endOffset == 237)
        #expect(resolved.cueSourcePath == "album.cue")
    }

    @Test("回库取不到：沿用入参，交给 Service 兜底告警")
    func fallsBackToIncomingWhenLibraryMisses() {
        let incoming = makeTrack(startOffset: nil, endOffset: nil)

        let resolved = LyricAlignmentActions.authoritativeTrack(for: incoming) { _ in nil }

        #expect(resolved == incoming)
        #expect(resolved.startOffset == nil)
    }

    // MARK: - WebDAV 准入 / 解析（2026-12-22）

    private func makeWebDAVTrack(
        stableId: String,
        serverId: String,
        remotePath: String,
        durationMs: Int?
    ) -> Track {
        var track = makeTrack(
            stableId: stableId,
            startOffset: nil,
            endOffset: nil,
            durationMs: durationMs
        )
        track.path = remotePath
        track.source = TrackSource.webdav.rawValue
        track.webdavServerId = serverId
        track.remotePath = remotePath
        return track
    }

    private func makeWebDAVEnvironment(
        root: URL
    ) throws -> (environment: WebDAVPlaybackEnvironment, server: WebDAVServer, baseURL: URL) {
        let cache = WebDAVCacheStore(rootURL: root)
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "http://nas.local:8081/dav",
            username: "u",
            libraryRootPath: "music"
        )
        let environment = WebDAVPlaybackEnvironment(
            settings: WebDAVSettings(servers: [server]),
            cache: cache
        )
        let baseURL = try #require(try? WebDAVPath.normalizeBaseURL(server.serverURL))
        return (environment, server, baseURL)
    }

    @Test("audioFileExists：本地行走 LibraryRoot（存在 / 缺失 / 空路径）")
    func localAudioFileExistence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-actions-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = dir.appendingPathComponent("audio.mp3")
        try Data([1, 2, 3]).write(to: audio)

        var track = makeTrack(startOffset: nil, endOffset: nil)
        track.path = audio.path
        #expect(LyricAlignmentActions.audioFileExists(for: track))

        track.path = dir.appendingPathComponent("missing.mp3").path
        #expect(!LyricAlignmentActions.audioFileExists(for: track))

        track.path = ""
        #expect(!LyricAlignmentActions.audioFileExists(for: track))
    }

    @Test("WebDAV 准入：缓存命中可对齐；未缓存 / 时长未知给对应原因（不触发下载）")
    func webdavAudioFileExistenceAndAdmission() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-actions-webdav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try makeWebDAVEnvironment(root: root)
        let remote = "music/a.mp3"
        let cachedURL = WebDAVCacheLayout.fileURL(
            root: root,
            baseURL: fixture.baseURL,
            remotePath: remote
        )
        let track = makeWebDAVTrack(
            stableId: "webdav:nas.local-8081:abc123",
            serverId: fixture.server.id.uuidString,
            remotePath: remote,
            durationMs: 20_000
        )

        // cache-miss：未缓存 → 不存在，且辅助入口绝不触发下载（缓存根仍为空）。
        #expect(!LyricAlignmentActions.audioFileExists(for: track, environment: fixture.environment))
        #expect(!FileManager.default.fileExists(atPath: cachedURL.path))

        try FileManager.default.createDirectory(
            at: cachedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([1, 2, 3]).write(to: cachedURL)
        #expect(LyricAlignmentActions.audioFileExists(for: track, environment: fixture.environment))

        let lyrics = Lyrics(
            plainLyrics: "第一句\n第二句",
            syncedLyrics: [
                LyricsLine(timestamp: nil, text: "第一句", translation: nil, roman: nil),
                LyricsLine(timestamp: nil, text: "第二句", translation: nil, roman: nil),
            ],
            isInstrumental: false,
            source: .lrclib
        )
        let unsupportedReason: LyricAlignmentFeature.UnavailableReason = .unsupportedSystem
        if LyricAlignmentFeature.isSupported {
            #expect(LyricAlignmentActions.canOfferTimelineAnalysis(
                for: track,
                lyrics: lyrics,
                environment: fixture.environment
            ))
            var noDuration = track
            noDuration.durationMs = nil
            #expect(LyricAlignmentFeature.offerUnavailableReason(
                track: noDuration,
                fileExists: LyricAlignmentActions.audioFileExists(
                    for: noDuration,
                    environment: fixture.environment
                )
            ) == .unknownDuration)
        } else {
            #expect(LyricAlignmentFeature.offerUnavailableReason(track: track, fileExists: true) == unsupportedReason)
        }

        try FileManager.default.removeItem(at: cachedURL)
        #expect(!LyricAlignmentActions.audioFileExists(for: track, environment: fixture.environment))
        let missingFileReason = LyricAlignmentFeature.offerUnavailableReason(track: track, fileExists: false)
        #expect(missingFileReason == (LyricAlignmentFeature.isSupported ? .missingAudioFile : unsupportedReason))
    }

    @Test("authoritativeTrack：WebDAV 快照缺 durationMs 时回库取到权威时长")
    func webdavAuthoritativeTrackBringsDuration() {
        let incoming = makeWebDAVTrack(
            stableId: "webdav:nas.local-8081:def456",
            serverId: UUID().uuidString,
            remotePath: "music/a.mp3",
            durationMs: nil
        )
        var fresh = incoming
        fresh.durationMs = 20_000

        let resolved = LyricAlignmentActions.authoritativeTrack(for: incoming) { stableId in
            #expect(stableId == incoming.stableId)
            return fresh
        }

        #expect(resolved.durationMs == 20_000)
        #expect(resolved.isWebDAV)
    }
}
