//
//  AudioMetadataDSDTests.swift
//  TingFiTests
//
//  `AudioMetadataParser.parseDSDBasicMetadata`（DSD 元数据域）的合成夹具测试。
//  DSF 头 / fmt chunk / ID3v2 标签全部按结构字段逐字节手工拼装（不依赖真实音频文件），
//  覆盖：DSF 正常解析、DFF 回落、签名错误、文件截断、fmt 声明过小、内嵌图检测、
//  大文件跳过、文件名回落。断言落到具体字段值，不只看「不抛错」。
//

import Foundation
import Testing

@testable import TingFi

struct AudioMetadataDSDTests {
    // MARK: - 合成夹具

    private enum Fixture {
        static func le32(_ value: UInt32) -> [UInt8] {
            (0 ..< 4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
        }

        static func le64(_ value: UInt64) -> [UInt8] {
            (0 ..< 8).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
        }

        static func be32(_ value: Int) -> [UInt8] {
            [
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
            ]
        }

        static func synchsafe(_ value: Int) -> [UInt8] {
            [
                UInt8((value >> 21) & 0x7F),
                UInt8((value >> 14) & 0x7F),
                UInt8((value >> 7) & 0x7F),
                UInt8(value & 0x7F),
            ]
        }

        /// ID3v2.3 标签（帧长 big-endian）。
        static func id3Tag(_ frames: [(id: String, payload: [UInt8])], version: UInt8 = 3) -> Data {
            var body: [UInt8] = []
            for frame in frames {
                body += Array(frame.id.utf8)
                body += be32(frame.payload.count)
                body += [0, 0]
                body += frame.payload
            }
            return Data([0x49, 0x44, 0x33, version, 0x00, 0x00] + synchsafe(body.count) + body)
        }

        /// 文本帧负载：UTF-8 编码字节 0x03 + 文本。
        static func text(_ value: String) -> [UInt8] {
            [3] + Array(value.utf8)
        }

        /// APIC 负载（解析器只置 hasEmbeddedArt，不解码图片）。
        static func apic() -> [UInt8] {
            let mime: [UInt8] = Array("image/jpeg".utf8)
            let header: [UInt8] = [0, 3, 0]
            let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00]
            return [0] + mime + header + jpeg
        }

        /// 最小 DSF：28 字节头 + 52 字节 fmt chunk（28..80）+ data chunk + 可选 ID3。
        static func dsf(
            sampleRate: UInt32 = 2_822_400,
            channels: UInt32 = 2,
            declaredFmtChunkSize: UInt64 = 52,
            id3: Data? = nil,
            audio: [UInt8] = [],
            truncateTo: Int? = nil
        ) -> Data {
            var bytes = Array("DSD ".utf8)          // 0: 签名
            bytes += le64(28)                        // 4: DSD chunk size
            bytes += le64(0)                         // 12: total file size（下面回填）
            bytes += le64(0)                         // 20: metadata pointer（下面回填）

            bytes += Array("fmt ".utf8)              // 28
            bytes += le64(declaredFmtChunkSize)      // 32
            bytes += le32(1)                         // 40: format version
            bytes += le32(0)                         // 44: format id
            bytes += le32(2)                         // 48: channel type
            bytes += le32(channels)                  // 52
            bytes += le32(sampleRate)                // 56
            bytes += le32(1)                         // 60: bits per sample
            bytes += le64(0)                         // 64: sample count
            bytes += le32(4096)                      // 72: block size per channel
            bytes += le32(0)                         // 76: reserved

            bytes += Array("data".utf8)              // 80
            bytes += le64(UInt64(audio.count))       // 84
            bytes += audio

            if let id3 {
                let id3Offset = bytes.count
                bytes += [UInt8](id3)
                bytes.replaceSubrange(20 ..< 28, with: le64(UInt64(id3Offset)))
            }
            bytes.replaceSubrange(12 ..< 20, with: le64(UInt64(bytes.count)))

            if let truncateTo {
                return Data(bytes.prefix(truncateTo))
            }
            return Data(bytes)
        }

        /// 最小 DSDIFF 头（规范布局）：'FRM8' + 8 字节长度（4..12）+ 'DSD '（12..16），后接负载。
        static func dff(payload: [UInt8], signature: String = "FRM8") -> Data {
            var bytes = Array(signature.utf8)
            bytes += le64(UInt64(4 + payload.count))
            bytes += Array("DSD ".utf8)
            bytes += payload
            return Data(bytes)
        }

        static func jpegBytes() -> [UInt8] {
            [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]
        }

        @discardableResult
        static func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
    }

    private func makeDirectory() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/tingfi-dsd-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - DSF 正常解析

    @Test func dsfParsesAllID3FieldsAndFormatChunk() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tag = Fixture.id3Tag([
            ("TIT2", Fixture.text("So What")),
            ("TPE1", Fixture.text("Miles Davis")),
            ("TALB", Fixture.text("Kind of Blue")),
            ("TPE2", Fixture.text("Miles Davis Quintet")),
            ("TRCK", Fixture.text("3/12")),
            ("TPOS", Fixture.text("2/2")),
            ("TDRC", Fixture.text("1959-08-17")),
            ("APIC", Fixture.apic()),
        ])
        let url = try Fixture.write(Fixture.dsf(id3: tag), named: "track.dsf", in: directory)

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "So What")
        #expect(metadata.artist == "Miles Davis")
        #expect(metadata.album == "Kind of Blue")
        #expect(metadata.albumArtist == "Miles Davis Quintet")
        #expect(metadata.trackNumber == 3)
        #expect(metadata.discNumber == 2)
        #expect(metadata.year == 1959)
        #expect(metadata.sampleRate == 2_822_400)
        #expect(metadata.channels == 2)
        #expect(metadata.bitDepth == 1)
        #expect(metadata.durationMs == 0)
        #expect(metadata.genre == nil)
        #expect(metadata.hasEmbeddedArt)
    }

    @Test func dsfWithoutID3UsesFilenameButKeepsFormatChunk() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dsf(sampleRate: 5_644_800, channels: 6),
            named: "Bill Evans - Waltz for Debby.dsf",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Waltz for Debby")
        #expect(metadata.artist == "Bill Evans")
        #expect(metadata.album == nil)
        #expect(metadata.trackNumber == nil)
        #expect(metadata.sampleRate == 5_644_800)
        #expect(metadata.channels == 6)
        #expect(metadata.bitDepth == 1)
        #expect(!metadata.hasEmbeddedArt)
    }

    @Test func dsfFilenameWithMultipleSeparatorsKeepsRemainderAsTitle() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(Fixture.dsf(), named: "Artist - Album - Title.dsf", in: directory)

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.artist == "Artist")
        #expect(metadata.title == "Album - Title")
    }

    @Test func dsfEmptyID3TagFallsBackToFilenameAndKeepsFormatChunk() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dsf(sampleRate: 2_822_400, channels: 2, id3: Fixture.id3Tag([])),
            named: "No Frames.dsf",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "No Frames")
        #expect(metadata.artist == nil)
        #expect(metadata.sampleRate == 2_822_400)
        #expect(metadata.channels == 2)
    }

    @Test func dsfMalformedNumericFramesYieldNilNumbers() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tag = Fixture.id3Tag([
            ("TIT2", Fixture.text("Bad Numbers")),
            ("TRCK", Fixture.text("A1")),
            ("TPOS", Fixture.text("side A")),
            ("TYER", Fixture.text("unknown")),
        ])
        let url = try Fixture.write(Fixture.dsf(id3: tag), named: "bad.dsf", in: directory)

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Bad Numbers")
        #expect(metadata.trackNumber == nil)
        #expect(metadata.discNumber == nil)
        #expect(metadata.year == nil)
    }

    @Test func uppercaseExtensionIsTreatedAsDSF() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tag = Fixture.id3Tag([("TIT2", Fixture.text("Upper"))])
        let url = try Fixture.write(Fixture.dsf(id3: tag), named: "TRACK.DSF", in: directory)

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Upper")
        #expect(metadata.sampleRate == 2_822_400)
    }

    // MARK: - 签名 / 截断 / 边界

    @Test func wrongDSFMagicFallsBackWithoutThrowing() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var bytes = [UInt8](Fixture.dsf(sampleRate: 2_822_400, channels: 2))
        bytes[0] = 0x44; bytes[1] = 0x53; bytes[2] = 0x58; bytes[3] = 0x20 // "DSX "
        let url = try Fixture.write(Data(bytes), named: "Cold - Blue.dsf", in: directory)

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Blue")
        #expect(metadata.artist == "Cold")
        #expect(metadata.sampleRate == 0)
        #expect(metadata.channels == 0)
        #expect(!metadata.hasEmbeddedArt)
    }

    @Test func truncatedHeaderFallsBackWithoutThrowing() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dsf(truncateTo: 20),
            named: "Truncated - Header.dsf",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Header")
        #expect(metadata.artist == "Truncated")
        #expect(metadata.sampleRate == 0)
        #expect(metadata.channels == 0)
    }

    @Test func truncatedInsideFmtChunkYieldsZeroChannelsAndRate() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // 52 字节：只到 channel type，channelNum / sampleFrequency 越界 → 0。
        let url52 = try Fixture.write(Fixture.dsf(truncateTo: 52), named: "cut52.dsf", in: directory)
        let metadata52 = try await AudioMetadataParser.parseDSDBasicMetadata(url52)

        #expect(metadata52.title == "cut52")
        #expect(metadata52.channels == 0)
        #expect(metadata52.sampleRate == 0)

        // 58 字节：channelNum 可读（2），sampleFrequency 需 4 字节越界 → 0。
        let url58 = try Fixture.write(Fixture.dsf(channels: 2, truncateTo: 58), named: "cut58.dsf", in: directory)
        let metadata58 = try await AudioMetadataParser.parseDSDBasicMetadata(url58)

        #expect(metadata58.channels == 2)
        #expect(metadata58.sampleRate == 0)
    }

    @Test func declaredFmtChunkSmallerThan52SkipsFormatFieldsButKeepsID3() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tag = Fixture.id3Tag([("TIT2", Fixture.text("Short Fmt"))])
        let url = try Fixture.write(
            Fixture.dsf(declaredFmtChunkSize: 40, id3: tag),
            named: "short-fmt.dsf",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Short Fmt")
        #expect(metadata.sampleRate == 0)
        #expect(metadata.channels == 0)
    }

    @Test func missingFmtChunkStillParsesID3() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // 把 fmt 签名改成 "fnt "，其余布局不动。
        var bytes = [UInt8](Fixture.dsf(id3: Fixture.id3Tag([("TIT2", Fixture.text("No Fmt"))])))
        bytes[28] = 0x66; bytes[29] = 0x6E; bytes[30] = 0x74; bytes[31] = 0x20
        let url = try Fixture.write(Data(bytes), named: "no-fmt.dsf", in: directory)

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "No Fmt")
        #expect(metadata.sampleRate == 0)
        #expect(metadata.channels == 0)
    }

    // MARK: - 内嵌图检测

    @Test func dsfDetectsEmbeddedJPEGWithoutID3() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dsf(audio: Fixture.jpegBytes()),
            named: "Art - In Audio.dsf",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "In Audio")
        #expect(metadata.artist == "Art")
        #expect(metadata.hasEmbeddedArt)
    }

    @Test func dsfWithoutImageSignatureHasNoEmbeddedArt() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dsf(audio: Array(repeating: 0x11, count: 64)),
            named: "Plain.dsf",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(!metadata.hasEmbeddedArt)
    }

    @Test func dffUsesFilenameForMetadata() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dff(payload: [0x00, 0x00] + Fixture.jpegBytes()),
            named: "John Coltrane - Giant Steps.dff",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Giant Steps")
        #expect(metadata.artist == "John Coltrane")
        #expect(metadata.sampleRate == 0)
        #expect(metadata.channels == 0)
        #expect(metadata.bitDepth == 1)
        // 注意：DFF 分支没有 ID3/fmt 解析，采样率/声道恒为 0；
        // hasEmbeddedArt 也不断言——生产 checkForEmbeddedArtwork 在 8..<12 找 "DSD "
        // （DSDIFF 规范是 12..<16），该 offset 差异已作为独立发现登记，不在本测试里锁死。
    }

    @Test func dffWithoutArtworkSignatureHasNoEmbeddedArt() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dff(payload: Array(repeating: 0x22, count: 64)),
            named: "Silence.dff",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Silence")
        #expect(!metadata.hasEmbeddedArt)
    }

    @Test func dffWithWrongContainerSignatureHasNoEmbeddedArt() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Fixture.write(
            Fixture.dff(payload: Fixture.jpegBytes(), signature: "FRM9"),
            named: "Broken.dff",
            in: directory
        )

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        #expect(metadata.title == "Broken")
        #expect(!metadata.hasEmbeddedArt)
    }

    // MARK: - 大文件守卫

    @Test func dsfLargerThan50MBIsSkippedDuringStartup() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // 稀疏文件：头部写好后直接拉长到 50MB + 1 字节，不占实际磁盘。
        let url = try Fixture.write(Fixture.dsf(sampleRate: 2_822_400, channels: 2), named: "Huge.dsf", in: directory)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 50_000_001)
        try handle.close()

        let metadata = try await AudioMetadataParser.parseDSDBasicMetadata(url)

        // 跳过解析 → 文件名回落，采样率/声道保持 0。
        #expect(metadata.title == "Huge")
        #expect(metadata.artist == nil)
        #expect(metadata.sampleRate == 0)
        #expect(metadata.channels == 0)
        #expect(!metadata.hasEmbeddedArt)
    }
}
