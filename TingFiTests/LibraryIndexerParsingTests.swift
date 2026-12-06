//
//  LibraryIndexerParsingTests.swift
//  TingFiTests
//
//  LibraryIndexer+Parsing.swift 的特征测试：**艺术家名解析链**（parseArtistNames /
//  cleanArtistName / displayArtistName）经由唯一可达入口 parseAudioFile 驱动。
//
//  为什么不直接调那几个函数：它们是 fileprivate/private（`nonisolated private func`），
//  测试 target 看不到 —— 唯一入口是 parseAudioFile。因此这里用**合成 FLAC 字节**
//  （自己写 Vorbis comment：ARTIST / ALBUMARTIST / TITLE / ALBUM）+ 内存库驱动
//  真实解析链，断言落库后的 artist / album 结果（可观察输出），不复制生产逻辑。
//
//  覆盖率口径（2026-12-06）：该文件 366 行覆盖 230 行；未覆盖主要是
//  parseArtistNames 30/34 行、cleanArtistName 30/30 行从未执行过（0%）。
//  该链正是 issue #16 / #81（多艺术家、feat. 客串、专辑按专辑艺术家聚合）的现场。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

@MainActor
struct LibraryIndexerParsingTests {
    // MARK: - 内存库 + indexer

    /// 解析守卫：只兜真挂死，不是被测语义（同 LibraryImportOutcomeTests 的口径）。
    private static let incidentalParseTimeout: TimeInterval = 300

    private static func makeIndexer() throws -> (indexer: LibraryIndexer, manager: DatabaseManager) {
        let manager = DatabaseManager(dbWriter: try DatabaseQueue())
        try manager.createTables()
        return (LibraryIndexer(databaseManager: manager, parseTimeout: incidentalParseTimeout), manager)
    }

    // MARK: - 合成 FLAC（原生解析器只读块结构，不需要音频流）

    private static func littleEndianUInt32(_ value: Int) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    private static func vorbisCommentBlock(_ comments: [(key: String, value: String)]) -> [UInt8] {
        let vendor = Array("tingfi-tests".utf8)
        var payload = littleEndianUInt32(vendor.count) + vendor
        payload += littleEndianUInt32(comments.count)
        for comment in comments {
            let entry: [UInt8] = Array("\(comment.key)=\(comment.value)".utf8)
            payload += littleEndianUInt32(entry.count) + entry
        }

        let size = payload.count
        return [0x84, // isLast(0x80) | VORBIS_COMMENT(4)
                UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)]
            + payload
    }

    /// 写一个 >1KB 的 FLAC 文件（解析器会拒绝 <=1024 字节的文件）。
    private static func writeFlac(
        named name: String,
        comments: [(key: String, value: String)]
    ) throws -> URL {
        var bytes = Array("fLaC".utf8)
        bytes += vorbisCommentBlock(comments)
        bytes += [UInt8](repeating: 0, count: 2048) // 尾部填充：越过 fileSize > 1024 门

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryIndexerParsingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func artistNames(_ ids: [Int64], _ manager: DatabaseManager) throws -> [String] {
        try ids.compactMap { try manager.getArtist(byId: $0)?.name }
    }

    // MARK: - 多艺术家拆分

    @Test("ARTIST 'A; B feat. C'：feat. 客串也算独立艺术家，且保持出现顺序")
    func splitsFeaturedArtists() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let url = try Self.writeFlac(named: "multi.flac", comments: [
            ("TITLE", "Song"),
            ("ARTIST", "周杰伦; 费玉清 feat. 张三"),
        ])

        let parsed = try await indexer.parseAudioFile(at: url, stableId: "sid-multi")
        let names = try artistNames(parsed.trackArtistIds, manager)

        #expect(names == ["周杰伦", "费玉清", "张三"])
        #expect(parsed.track.artistId == parsed.trackArtistIds.first)
    }

    @Test("YouTube 风格 ' - Topic' 后缀被剥离（否则同一歌手裂成两个）")
    func stripsTopicSuffix() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let url = try Self.writeFlac(named: "topic.flac", comments: [
            ("TITLE", "Song"),
            ("ARTIST", "Lofi Girl - Topic"),
        ])

        let parsed = try await indexer.parseAudioFile(at: url, stableId: "sid-topic")
        let names = try artistNames(parsed.trackArtistIds, manager)

        #expect(names == ["Lofi Girl"])
    }

    @Test("去重按「忽略大小写与变音符号」：同一歌手不同写法只入库一次")
    func collapsesDuplicateArtists() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let url = try Self.writeFlac(named: "dup.flac", comments: [
            ("TITLE", "Song"),
            ("ARTIST", "AC/DC; ac/dc; AC/DC"),
        ])

        let parsed = try await indexer.parseAudioFile(at: url, stableId: "sid-dup")
        let names = try artistNames(parsed.trackArtistIds, manager)

        #expect(names == ["AC/DC"])
    }

    @Test("ID3v2.4 多值 NUL 分隔（A\\0B）也拆成两个艺术家")
    func splitsNulSeparatedArtists() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let url = try Self.writeFlac(named: "nul.flac", comments: [
            ("TITLE", "Song"),
            ("ARTIST", "Alpha\u{0}Beta"),
        ])

        let parsed = try await indexer.parseAudioFile(at: url, stableId: "sid-nul")
        let names = try artistNames(parsed.trackArtistIds, manager)

        #expect(names == ["Alpha", "Beta"])
    }

    // MARK: - 缺字段兜底

    @Test("没有 ARTIST / TITLE：艺术家回落本地化「未知艺术家」，标题回落文件名")
    func missingTagsFallBack() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let url = try Self.writeFlac(named: "Untagged Song.flac", comments: [("ALBUM", "Album")])

        let parsed = try await indexer.parseAudioFile(at: url, stableId: "sid-untagged")
        let names = try artistNames(parsed.trackArtistIds, manager)

        #expect(names == [Localized.unknownArtist])
        #expect(parsed.track.title == "Untagged Song")
        #expect(parsed.track.path == url.path)
    }

    // MARK: - 专辑按「专辑艺术家」聚合（issue #81）

    @Test("ALBUMARTIST 与 ARTIST 不同：专辑主艺术家 = 专辑艺术家，展示名用 ' / ' 连接")
    func albumKeyedOnAlbumArtist() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let url = try Self.writeFlac(named: "album.flac", comments: [
            ("TITLE", "Song"),
            ("ALBUM", "合集"),
            ("ARTIST", "Main Artist"),
            ("ALBUMARTIST", "Various; Guest"),
        ])

        let parsed = try await indexer.parseAudioFile(at: url, stableId: "sid-album")
        let albumId = try #require(parsed.track.albumId)
        let album = try #require(try manager.getAlbum(byId: albumId))
        let albumArtistId = try #require(album.artistId)
        let albumArtistName = try #require(try manager.getArtist(byId: albumArtistId)?.name)
        let trackArtistNames = try artistNames(parsed.trackArtistIds, manager)

        #expect(albumArtistName == "Various")
        #expect(album.albumArtist == "Various / Guest")
        #expect(trackArtistNames == ["Main Artist"])
    }
}
