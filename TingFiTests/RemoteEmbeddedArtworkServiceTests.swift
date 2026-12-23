//
//  RemoteEmbeddedArtworkServiceTests.swift
//  TingFiTests
//
//  target: ios-only
//
//  远端（SMB / WebDAV）内嵌封面读取服务的注入式单测（2026-12-23）。
//  fixture 全部合成字节，注入 mock reader（无真实网络 / Keychain）；覆盖：
//  MP3 v2.3/v2.4 APIC、无 ID3 / 超上限 / 截断、FLAC 跳过非 PICTURE 块体、
//  并发合并、negative cache 与失效、展示 Track 构造口径。
//

import Foundation
import Testing

@testable import TingFi

// MARK: - 测试替身

private actor RecordingArtworkReader: RemoteArtworkReading {
    private let bytes: Data
    private let delayNanoseconds: UInt64
    private var recorded: [(offset: Int64, length: Int)] = []

    init(bytes: Data, delayNanoseconds: UInt64 = 0) {
        self.bytes = bytes
        self.delayNanoseconds = delayNanoseconds
    }

    func read(offset: Int64, length: Int) async throws -> Data {
        recorded.append((offset: offset, length: length))
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        guard offset >= 0, offset < Int64(bytes.count), length > 0 else { return Data() }
        let start = Int(offset)
        let end = min(bytes.count, start + length)
        return bytes.subdata(in: start ..< end)
    }

    func reads() -> [(offset: Int64, length: Int)] {
        recorded
    }

    func callCount() -> Int {
        recorded.count
    }
}

// MARK: - 合成 fixture

private enum RemoteArtworkFixture {
    /// 1x1 PNG（ScrapeLogic.validateCoverData 接受，UIImage 可解码）。
    static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    static func synchsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F),
        ]
    }

    static func bigEndian(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
    }

    static func id3Tag(version: UInt8, body: [UInt8]) -> Data {
        Data([0x49, 0x44, 0x33, version, 0x00, 0x00] + synchsafe(body.count) + body)
    }

    static func apicFrame(image: Data, version: UInt8) -> [UInt8] {
        var payload: [UInt8] = [0]
        payload += Array("image/png".utf8) + [0]
        payload += [3]
        payload += [0]
        payload += image.map { $0 }
        let size = version >= 4 ? synchsafe(payload.count) : bigEndian(payload.count)
        return Array("APIC".utf8) + size + [0, 0] + payload
    }

    static func mp3(version: UInt8) -> Data {
        id3Tag(version: version, body: apicFrame(image: png, version: version))
    }

    static func flac(blocks: [(type: UInt8, isLast: Bool, body: Data)]) -> Data {
        var data = Data([0x66, 0x4C, 0x61, 0x43])
        for block in blocks {
            let headerByte = (block.isLast ? 0x80 : 0) | (block.type & 0x7F)
            let length = block.body.count
            data.append(contentsOf: [
                headerByte,
                UInt8((length >> 16) & 0xFF),
                UInt8((length >> 8) & 0xFF),
                UInt8(length & 0xFF),
            ])
            data.append(block.body)
        }
        return data
    }

    static func pictureBody(image: Data) -> Data {
        var data = Data()
        data.append(contentsOf: [0, 0, 0, 3])
        let mime = Data("image/png".utf8)
        data.append(contentsOf: bigEndian(mime.count))
        data.append(mime)
        data.append(contentsOf: bigEndian(0))
        data.append(contentsOf: [UInt8](repeating: 0, count: 16))
        data.append(contentsOf: bigEndian(image.count))
        data.append(image)
        return data
    }

    static func makeTrack(stableId: String, ext: String) -> Track {
        var track = WebDAVPlayback.makeTrack(
            displayName: "song.\(ext)",
            stableID: stableId,
            fileURL: URL(fileURLWithPath: "/tmp/song.\(ext)"),
            fileSize: nil
        )
        track.source = TrackSource.smb.rawValue
        track.smbServerId = UUID().uuidString
        track.remotePath = "Share/music/song.\(ext)"
        return track
    }
}

// MARK: - 测试

struct RemoteEmbeddedArtworkServiceTests {
    private func makeService(for reader: RecordingArtworkReader) -> RemoteEmbeddedArtworkService {
        RemoteEmbeddedArtworkService(readerFactory: { _ in reader })
    }

    @Test("远端 MP3 v2.3 / v2.4 APIC 提取成功，读取不越过标签体")
    func mp3ExtractsArtwork() async {
        for version: UInt8 in [3, 4] {
            let bytes = RemoteArtworkFixture.mp3(version: version)
            let reader = RecordingArtworkReader(bytes: bytes)
            let service = makeService(for: reader)
            let track = RemoteArtworkFixture.makeTrack(stableId: "smb:mp3:\(version)", ext: "mp3")
            let image = await service.artwork(for: track)
            #expect(image != nil, "ID3v2.\(version) APIC 应提取成功")
            let reads = await reader.reads()
            #expect(reads.first?.offset == 0)
            #expect(reads.first?.length == ID3v2Reader.headerSize)
            #expect(reads.allSatisfy { $0.offset + Int64($0.length) <= Int64(bytes.count) })
            #expect(reads.allSatisfy { $0.length <= RemoteEmbeddedArtworkService.maxReadChunkSize })
        }
    }

    @Test("MP3 无 ID3 / 标签体超上限 → nil 且不读体")
    func mp3RejectsBadHeader() async {
        let noID3 = Data(repeating: 0x41, count: 64)
        let reader = RecordingArtworkReader(bytes: noID3)
        let service = makeService(for: reader)
        let track = RemoteArtworkFixture.makeTrack(stableId: "smb:mp3:no-id3", ext: "mp3")
        #expect(await service.artwork(for: track) == nil)
        #expect(await reader.callCount() == 1)

        let oversized = Data([0x49, 0x44, 0x33, 3, 0, 0]
            + RemoteArtworkFixture.synchsafe(RemoteEmbeddedArtworkService.maxID3TagBodySize + 1))
        let reader2 = RecordingArtworkReader(bytes: oversized)
        let service2 = makeService(for: reader2)
        let track2 = RemoteArtworkFixture.makeTrack(stableId: "smb:mp3:oversized", ext: "mp3")
        #expect(await service2.artwork(for: track2) == nil)
        #expect(await reader2.callCount() == 1)
    }

    @Test("MP3 标签体截断 → nil")
    func mp3TruncatedBody() async {
        let header = Data([0x49, 0x44, 0x33, 3, 0, 0] + RemoteArtworkFixture.synchsafe(200))
        let truncated = header + Data(repeating: 0, count: 20)
        let reader = RecordingArtworkReader(bytes: truncated)
        let service = makeService(for: reader)
        let track = RemoteArtworkFixture.makeTrack(stableId: "smb:mp3:truncated", ext: "mp3")
        #expect(await service.artwork(for: track) == nil)
    }

    @Test("远端 FLAC 跳过非 PICTURE 块体，命中 PICTURE 提取成功")
    func flacSkipsNonPictureBodies() async {
        let streamInfo = Data(repeating: 0xAA, count: 100)
        let picture = RemoteArtworkFixture.pictureBody(image: RemoteArtworkFixture.png)
        let flac = RemoteArtworkFixture.flac(blocks: [
            (type: 0, isLast: false, body: streamInfo),
            (type: FLACPictureParser.pictureBlockType, isLast: true, body: picture),
        ])
        let reader = RecordingArtworkReader(bytes: flac)
        let service = makeService(for: reader)
        let track = RemoteArtworkFixture.makeTrack(stableId: "smb:flac:ok", ext: "flac")
        let image = await service.artwork(for: track)
        #expect(image != nil)

        // STREAMINFO body 区间 = [8, 108)：读取范围不得与之相交（跳过而非读入）。
        let skippedRange = Int64(FLACPictureParser.streamMagic.count + FLACPictureParser.blockHeaderSize)
            ..< Int64(FLACPictureParser.streamMagic.count + FLACPictureParser.blockHeaderSize + streamInfo.count)
        let reads = await reader.reads()
        #expect(!reads.isEmpty)
        for read in reads {
            let range = read.offset ..< (read.offset + Int64(read.length))
            #expect(range.lowerBound >= skippedRange.upperBound || range.upperBound <= skippedRange.lowerBound)
        }
        #expect(reads.contains { $0.offset == skippedRange.upperBound })
    }

    @Test("FLAC PICTURE 体超上限 / 签名不符 → nil 且不读体")
    func flacRejectsOversizedOrBadMagic() async {
        let oversizedHeader = Data([0x66, 0x4C, 0x61, 0x43,
                                    0x80 | FLACPictureParser.pictureBlockType,
                                    UInt8((RemoteEmbeddedArtworkService.maxFLACPictureBodySize + 1) >> 16 & 0xFF),
                                    UInt8((RemoteEmbeddedArtworkService.maxFLACPictureBodySize + 1) >> 8 & 0xFF),
                                    UInt8((RemoteEmbeddedArtworkService.maxFLACPictureBodySize + 1) & 0xFF)])
        let reader = RecordingArtworkReader(bytes: oversizedHeader)
        let service = makeService(for: reader)
        let track = RemoteArtworkFixture.makeTrack(stableId: "smb:flac:oversized", ext: "flac")
        #expect(await service.artwork(for: track) == nil)
        #expect(await reader.callCount() == 2)

        let badMagic = Data("XXXX".utf8) + Data(repeating: 0, count: 16)
        let reader2 = RecordingArtworkReader(bytes: badMagic)
        let service2 = makeService(for: reader2)
        let track2 = RemoteArtworkFixture.makeTrack(stableId: "smb:flac:badmagic", ext: "flac")
        #expect(await service2.artwork(for: track2) == nil)
        #expect(await reader2.callCount() == 1)
    }

    @Test("同 stableId 并发只读一次；失败记 negative cache 不再读")
    func dedupeAndNegativeCache() async {
        let bytes = RemoteArtworkFixture.mp3(version: 4)
        let baselineReader = RecordingArtworkReader(bytes: bytes)
        let baselineService = makeService(for: baselineReader)
        let track = RemoteArtworkFixture.makeTrack(stableId: "smb:dedupe", ext: "mp3")
        _ = await baselineService.artwork(for: track)
        let baselineCalls = await baselineReader.callCount()
        #expect(baselineCalls > 0)

        let reader = RecordingArtworkReader(bytes: bytes, delayNanoseconds: 30_000_000)
        let service = makeService(for: reader)
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0 ..< 5 {
                group.addTask {
                    await service.artwork(for: track) != nil
                }
            }
            var values: [Bool] = []
            for await value in group { values.append(value) }
            return values
        }
        #expect(results.count == 5)
        #expect(results.allSatisfy { $0 })
        #expect(await reader.callCount() == baselineCalls)

        let failingReader = RecordingArtworkReader(bytes: Data(repeating: 0x41, count: 32))
        let failingService = makeService(for: failingReader)
        let failingTrack = RemoteArtworkFixture.makeTrack(stableId: "smb:negative", ext: "mp3")
        #expect(await failingService.artwork(for: failingTrack) == nil)
        #expect(await failingReader.callCount() == 1)
        #expect(await failingService.artwork(for: failingTrack) == nil)
        #expect(await failingReader.callCount() == 1)
        await failingService.invalidate(stableId: failingTrack.stableId)
        #expect(await failingService.artwork(for: failingTrack) == nil)
        #expect(await failingReader.callCount() == 2)
    }

    @Test("展示用 Track 构造：stableId / source / server id / remotePath / 缓存路径口径")
    func displayTrackShape() {
        let smbServer = SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: "Media",
            username: "user"
        )
        let smbBaseURL = SMBIdentity.baseURL(for: smbServer)
        let smbEntry = SMBEntry(name: "Song.mp3", isDirectory: false, size: 123, modifiedDate: nil)
        let smbTrack = RemoteLibraryDisplayTrack.smbTrack(
            entry: smbEntry,
            server: smbServer,
            directory: "Music",
            baseURL: smbBaseURL
        )
        let smbRemote = "Media/Music/Song.mp3"
        #expect(smbTrack?.source == TrackSource.smb.rawValue)
        #expect(smbTrack?.smbServerId == smbServer.id.uuidString)
        #expect(smbTrack?.remotePath == smbRemote)
        #expect(smbTrack?.stableId == SMBIdentity.stableID(baseURL: smbBaseURL!, remotePath: smbRemote))
        #expect(smbTrack?.title == "Song")
        #expect(smbTrack?.path == WebDAVCacheLayout.fileURL(
            root: WebDAVCacheStore.smbDefaultRootURL(),
            baseURL: smbBaseURL!,
            remotePath: smbRemote
        ).path)

        let webDAVServer = WebDAVServer(
            displayName: "DAV",
            serverURL: "https://nas.local/dav/",
            username: "user"
        )
        let webDAVBaseURL = try? WebDAVPath.normalizeBaseURL(webDAVServer.serverURL)
        let entry = WebDAVEntry(
            href: "/dav/Music/Song.flac",
            displayName: "Song.flac",
            isDirectory: false,
            contentLength: 456,
            lastModified: nil,
            contentType: "audio/flac"
        )
        let cacheRoot = URL(fileURLWithPath: "/tmp/remote-artwork-test-cache", isDirectory: true)
        let webDAVTrack = RemoteLibraryDisplayTrack.webDAVTrack(
            entry: entry,
            server: webDAVServer,
            directory: "Music",
            baseURL: webDAVBaseURL,
            cacheRoot: cacheRoot
        )
        let webDAVRemote = "Music/Song.flac"
        #expect(webDAVTrack?.source == TrackSource.webdav.rawValue)
        #expect(webDAVTrack?.webdavServerId == webDAVServer.id.uuidString)
        #expect(webDAVTrack?.remotePath == webDAVRemote)
        #expect(webDAVTrack?.stableId == WebDAVLibraryIdentity.stableID(
            baseURL: webDAVBaseURL!,
            remotePath: webDAVRemote
        ))
        #expect(webDAVTrack?.title == "Song")
        #expect(webDAVTrack?.path == WebDAVCacheLayout.fileURL(
            root: cacheRoot,
            baseURL: webDAVBaseURL!,
            remotePath: webDAVRemote
        ).path)
    }
}
