//
//  LyricsParsingEdgeCaseTests.swift
//  TingFiTests
//
//  LyricsParsing.swift 的特征测试：LRC 文本解析 + 内嵌歌词二进制提取。
//
//  覆盖率口径（2026-12-06 CI 报告）：本文件 306 可执行行仅覆盖 100 行，
//  未覆盖的 206 行**几乎全部**在「内嵌歌词提取」一侧（FLAC Vorbis comment、
//  ID3v2.3/2.4 USLT/SYLT、扫描式兜底、DSF 指针）——LRC 文本解析那两段
//  （parseLyrics / parseSyncedLyrics）已被 NeteaseLyricsTests & MultiTimestampLRCTests
//  覆盖到 97%+。因此这里的重心是提取链，LRC 段只补真正没有断言过的边角
//  （分数位数、三位分钟、CRLF、畸形时间戳）。
//
//  fixture 全部为**合成字节**（自己拼 FLAC 块 / ID3 帧），不依赖真实音频文件。
//  每条用例都对应一个「真实可能的缺陷形状」，说明见测试名与报告。
//

import Foundation
import Testing

@testable import TingFi

struct LyricsParsingEdgeCaseTests {
    // MARK: - 临时文件

    private static func writeTempFile(_ data: Data, named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyricsParsingEdgeCaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: - 字节拼装

    private static func littleEndianUInt32(_ value: Int) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    private static func synchsafeUInt32(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F),
        ]
    }

    /// FLAC 元数据块：1 字节（isLast|type）+ 3 字节大端长度 + 负载。
    private static func flacBlock(type: UInt8, payload: [UInt8], isLast: Bool) -> [UInt8] {
        let size = payload.count
        return [isLast ? (0x80 | type) : type,
                UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)]
            + payload
    }

    /// Vorbis comment 负载：vendor 长度 + vendor + 条目数 + 每条（长度 + "KEY=VALUE"）。
    private static func vorbisComments(_ comments: [(key: String, value: String)]) -> [UInt8] {
        let vendor = Array("tingfi-tests".utf8)
        var bytes = littleEndianUInt32(vendor.count) + vendor
        bytes += littleEndianUInt32(comments.count)
        for comment in comments {
            let entry = Array("\(comment.key)=\(comment.value)".utf8)
            bytes += littleEndianUInt32(entry.count) + entry
        }
        return bytes
    }

    private static func flacFile(
        blocks: [(type: UInt8, payload: [UInt8])],
        truncateLastBy: Int = 0
    ) -> Data {
        var bytes = Array("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            var encoded = flacBlock(
                type: block.type,
                payload: block.payload,
                isLast: index == blocks.count - 1
            )
            if index == blocks.count - 1, truncateLastBy > 0 {
                encoded = Array(encoded.dropLast(min(truncateLastBy, encoded.count)))
            }
            bytes += encoded
        }
        return Data(bytes)
    }

    /// ID3v2 帧：4 字节 id + 4 字节长度（v2.4 synchsafe / 其余大端）+ 2 字节 flags + 负载。
    private static func id3Frame(id: String, payload: [UInt8], version: UInt8) -> [UInt8] {
        let size = payload.count
        let sizeBytes: [UInt8] = version >= 4
            ? synchsafeUInt32(size)
            : [UInt8((size >> 24) & 0xFF), UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)]
        return Array(id.utf8) + sizeBytes + [0, 0] + payload
    }

    /// ID3v2 标签：10 字节头 + 帧体（不足 10 字节时体积由调用方补足）。
    private static func id3Tag(version: UInt8, frames: [[UInt8]]) -> Data {
        let body = frames.flatMap { $0 }
        return Data([0x49, 0x44, 0x33, version, 0x00, 0x00] + synchsafeUInt32(body.count) + body)
    }

    /// USLT 负载：编码 + 语言 3 字节 + 描述 + 终止符 + 歌词。
    private static func usltPayload(encoding: UInt8, language: String = "eng", descriptor: String, lyrics: String) -> [UInt8] {
        [encoding] + Array(language.utf8) + Array(descriptor.utf8) + [0] + Array(lyrics.utf8)
    }

    // MARK: - FLAC 内嵌歌词（extractFlacLyrics）

    @Test("FLAC LYRICS 注释：按块解析后原样返回（含换行）")
    func flacLyricsComment() async throws {
        let data = Self.flacFile(blocks: [
            (type: 4, payload: Self.vorbisComments([("LYRICS", "第一行\n第二行"), ("TITLE", "歌名")])),
        ])
        let url = try Self.writeTempFile(data, named: "lyrics.flac")

        let lyrics = await LyricsManager.shared.extractFlacLyrics(from: url)
        #expect(lyrics == "第一行\n第二行")
    }

    @Test("FLAC 同时有 SYNCEDLYRICS 与 LYRICS：优先同步歌词（顺序契约）")
    func flacPrefersSyncedLyrics() async throws {
        let data = Self.flacFile(blocks: [
            (type: 4, payload: Self.vorbisComments([
                ("LYRICS", "纯文本歌词\n第二行"),
                ("SYNCEDLYRICS", "[00:01.00]同步歌词"),
            ])),
        ])
        let url = try Self.writeTempFile(data, named: "synced.flac")

        let lyrics = await LyricsManager.shared.extractFlacLyrics(from: url)
        #expect(lyrics == "[00:01.00]同步歌词")
    }

    @Test("FLAC LYRICS 为空串：跳过空值继续找可用的 UNSYNCEDLYRICS（不能返回空歌词）")
    func flacSkipsEmptyLyricsValue() async throws {
        // 单行且 <40 字的文本会命中 isUsableLyricsText 的「短描述」拒绝规则，
        // 这里用真实的多行歌词（换行本身即可用信号）
        let usable = "第一句歌词\n第二句歌词"
        let data = Self.flacFile(blocks: [
            (type: 4, payload: Self.vorbisComments([
                ("LYRICS", ""),
                ("UNSYNCEDLYRICS", usable),
            ])),
        ])
        let url = try Self.writeTempFile(data, named: "empty-value.flac")

        let lyrics = await LyricsManager.shared.extractFlacLyrics(from: url)
        #expect(lyrics == usable)
    }

    @Test("FLAC 块声明长度超过文件实际长度：返回 nil，不解崩溃、不越界读")
    func flacTruncatedBlockDoesNotCrash() async throws {
        let data = Self.flacFile(
            blocks: [(type: 4, payload: Self.vorbisComments([("LYRICS", "abc")]))],
            truncateLastBy: 6
        )
        let url = try Self.writeTempFile(data, named: "truncated.flac")

        let lyrics = await LyricsManager.shared.extractFlacLyrics(from: url)
        #expect(lyrics == nil)
    }

    @Test("非 FLAC 文件（签名不符）→ nil")
    func flacWrongMagic() async throws {
        let url = try Self.writeTempFile(Data("ID3\u{0}not a flac file".utf8), named: "not-flac.flac")

        let lyrics = await LyricsManager.shared.extractFlacLyrics(from: url)
        #expect(lyrics == nil)
    }

    @Test("FLAC 多块：第一个注释块无歌词时继续走到最后一个块（不能首个块就 break）")
    func flacWalksPastNonLyricsBlocks() async throws {
        let data = Self.flacFile(blocks: [
            (type: 0, payload: [UInt8](repeating: 0, count: 34)),
            (type: 4, payload: Self.vorbisComments([("TITLE", "只有标题")])),
            (type: 4, payload: Self.vorbisComments([("LYRICS", "最后一块的歌词\n第二行")])),
        ])
        let url = try Self.writeTempFile(data, named: "multi-block.flac")

        let lyrics = await LyricsManager.shared.extractFlacLyrics(from: url)
        #expect(lyrics == "最后一块的歌词\n第二行")
    }

    // MARK: - 扫描式 Vorbis 兜底（extractScannedVorbisLyrics / scanTextTags）

    @Test("扫描兜底：LYRICS= 取到下个标签前的内容，尾部控制字符被裁掉")
    func scannedVorbisStopsAtNextTag() async throws {
        let text = "junk-header\nLYRICS=[00:01.00]一\n[00:02.00]二\nTITLE=标题\nARTIST=歌手\n"
        let url = try Self.writeTempFile(Data(text.utf8), named: "scanned.ogg")

        let lyrics = await LyricsManager.shared.extractScannedVorbisLyrics(from: url)
        #expect(lyrics == "[00:01.00]一\n[00:02.00]二")
    }

    @Test("扫描兜底：键名大小写不敏感（小写 lyrics= 也命中）")
    func scannedVorbisCaseInsensitive() async throws {
        let text = "opus-header\nlyrics=大小写不敏感的歌词\n第二行\nTITLE=x\n"
        let url = try Self.writeTempFile(Data(text.utf8), named: "scanned-lower.ogg")

        let lyrics = await LyricsManager.shared.extractScannedVorbisLyrics(from: url)
        #expect(lyrics == "大小写不敏感的歌词\n第二行")
    }

    @Test("扫描兜底：没有任何歌词键 → nil（不能把二进制垃圾当歌词）")
    func scannedVorbisWithoutKeys() async throws {
        let url = try Self.writeTempFile(Data("OggS\u{0}binary\u{1}garbage\u{2}".utf8), named: "blind.ogg")

        let lyrics = await LyricsManager.shared.extractScannedVorbisLyrics(from: url)
        #expect(lyrics == nil)
    }

    // MARK: - ID3 / DSF 入口（extractID3Lyrics / extractScannedID3Lyrics / extractDSFLyrics）

    @Test("ID3v2.4 USLT：读文件头部的标签并返回歌词")
    func id3UsltLyrics() async throws {
        let tag = Self.id3Tag(version: 4, frames: [
            Self.id3Frame(id: "USLT", payload: Self.usltPayload(encoding: 3, descriptor: "", lyrics: "第一行\n第二行"), version: 4),
        ])
        let url = try Self.writeTempFile(tag, named: "tagged.mp3")

        let lyrics = await LyricsManager.shared.extractID3Lyrics(from: url)
        #expect(lyrics == "第一行\n第二行")
    }

    @Test("ID3v2.2 标签：版本门拒绝（只支持 v2.3 / v2.4）→ nil")
    func id3v22Rejected() async throws {
        let tag = Self.id3Tag(version: 2, frames: [
            Self.id3Frame(id: "ULT", payload: Self.usltPayload(encoding: 3, descriptor: "", lyrics: "老标签歌词\n第二行"), version: 2),
        ])
        let url = try Self.writeTempFile(tag, named: "ancient.mp3")

        let lyrics = await LyricsManager.shared.extractID3Lyrics(from: url)
        #expect(lyrics == nil)
    }

    @Test("扫描式 ID3：标签不在文件头（前面有容器字节）也能找到并解析")
    func scannedID3FindsOffsetTag() async throws {
        let tag = Self.id3Tag(version: 3, frames: [
            Self.id3Frame(id: "USLT", payload: Self.usltPayload(encoding: 3, descriptor: "desc", lyrics: "偏移标签歌词\n第二行"), version: 3),
        ])
        let prefix = Data([UInt8](repeating: 0xAB, count: 96))
        let url = try Self.writeTempFile(prefix + tag, named: "offset.mp3")

        let lyrics = await LyricsManager.shared.extractScannedID3Lyrics(from: url)
        #expect(lyrics == "偏移标签歌词\n第二行")
    }

    @Test("DSF：metadataPointer 指向 ID3 时读到歌词；指针越界 → nil")
    func dsfMetadataPointer() async throws {
        let tag = Self.id3Tag(version: 4, frames: [
            Self.id3Frame(id: "USLT", payload: Self.usltPayload(encoding: 3, descriptor: "", lyrics: "DSF 歌词\n第二行"), version: 4),
        ])
        let pointer = 28
        var header = [UInt8](repeating: 0, count: pointer)
        header[0 ... 3] = [0x44, 0x53, 0x44, 0x20]
        header[20 ... 27] = Array(Self.littleEndianUInt32(pointer)) + [0, 0, 0, 0]
        let url = try Self.writeTempFile(Data(header) + tag, named: "sized.dsf")

        let lyrics = await LyricsManager.shared.extractDSFLyrics(from: url)
        #expect(lyrics == "DSF 歌词\n第二行")

        var badHeader = header
        badHeader[20 ... 27] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]
        let badURL = try Self.writeTempFile(Data(badHeader) + tag, named: "bad-pointer.dsf")

        let badLyrics = await LyricsManager.shared.extractDSFLyrics(from: badURL)
        #expect(badLyrics == nil)
    }

    @Test("歌词可用性门槛：短单行描述被拒（避免把「description」当歌词），够长则接受")
    func usabilityGateRejectsShortDescription() async throws {
        let shortTag = Self.id3Tag(version: 4, frames: [
            Self.id3Frame(id: "USLT", payload: Self.usltPayload(encoding: 3, descriptor: "", lyrics: "Generic description text"), version: 4),
        ])
        let shortURL = try Self.writeTempFile(shortTag, named: "short.mp3")
        #expect(await LyricsManager.shared.extractID3Lyrics(from: shortURL) == nil)

        let longText = String(repeating: "长", count: 60)
        let longTag = Self.id3Tag(version: 4, frames: [
            Self.id3Frame(id: "USLT", payload: Self.usltPayload(encoding: 3, descriptor: "", lyrics: longText), version: 4),
        ])
        let longURL = try Self.writeTempFile(longTag, named: "long.mp3")
        #expect(await LyricsManager.shared.extractID3Lyrics(from: longURL) == longText)
    }

    // MARK: - LRC 文本解析（未被既有用例锁住的边角）

    @Test("分数位数换算：1/2/3 位小数按 10/100/1000 换算，无小数 = 0")
    func fractionDigitWidths() async {
        // 取值刻意选二进制可精确表示的数（.5 / .25 / .125），避免浮点舍入噪声
        let lines = await LyricsManager.shared.parseSyncedLyrics(
            "[00:01]无小数\n[00:02.5]一位\n[00:03.25]两位\n[00:04.125]三位"
        )
        #expect(lines.map(\.timestamp) == [1.0, 2.5, 3.25, 4.125])
    }

    @Test("分钟数允许三位（>99 分钟的长录音）：[123:45.5] = 7425.5 秒")
    func threeDigitMinutes() async {
        let lines = await LyricsManager.shared.parseSyncedLyrics("[123:45.5]长录音")
        #expect(lines.count == 1)
        #expect(lines.first?.timestamp == 7425.5)
        #expect(lines.first?.text == "长录音")
    }

    @Test("CRLF 换行 + 纯元数据行 + 空文本行：只产出有时间戳的行，文本不带 \\r")
    func crlfAndMetadataLines() async {
        let lines = await LyricsManager.shared.parseSyncedLyrics(
            "[ti:标题]\r\n[ar:歌手]\r\n[offset:+200]\r\n[00:01.00]第一句\r\n[00:02.00]   \r\n[00:03.00]第二句\r\n"
        )
        #expect(lines.map(\.text) == ["第一句", "", "第二句"])
        #expect(lines.map(\.timestamp) == [1.0, 2.0, 3.0])
    }

    @Test("畸形/截断时间戳不产生垃圾行：秒只有一位、四位数小数、无右括号")
    func malformedTimestampsSkipped() async {
        let lines = await LyricsManager.shared.parseSyncedLyrics(
            "[00:1]秒不足两位\n[00:01.1234]小数四位\n[00:01.00缺右括号\n正常内容"
        )
        #expect(lines.isEmpty)
    }

    @Test("只有元数据、没有时间戳的 LRC：整段走 plainLyrics，不被判成同步歌词")
    func metadataOnlyLyricsStayPlain() async {
        let text = "[ti:标题]\n[ar:歌手]\n[offset:0]\n[by:某人]"
        let lyrics = await LyricsManager.shared.parseLyrics(text, source: .lrclib)
        #expect(lyrics.syncedLyrics.isEmpty)
        #expect(lyrics.plainLyrics == text)
    }

    @Test("超大输入（5000 行同步歌词）：行数与时间戳顺序仍然正确")
    func largeLyricsInput() async {
        let body = (0 ..< 5000).map { "[03:20.00]第\($0)行" }.joined(separator: "\n")
        let lines = await LyricsManager.shared.parseSyncedLyrics(body)
        #expect(lines.count == 5000)
        #expect(lines.allSatisfy { $0.timestamp == 200.0 })
        #expect(lines.first?.text == "第0行")
        #expect(lines.last?.text == "第4999行")
    }
}
