//
//  RemoteEmbeddedArtworkService.swift
//  TingFi
//
//  远端（SMB / WebDAV）歌曲内嵌封面读取的唯一入口（2026-12-23）。
//
//  - 只读标签字节（ID3v2 头 + 标签体 / FLAC 块头 + PICTURE 块体），不整首下载。
//  - 解析全部复用既有唯一实现：ID3v2Reader / ID3ArtworkExtractor / FLACPictureParser /
//    ScrapeLogic.validateCoverData；本文件不写第二份 ID3/FLAC/图片魔数解析。
//  - 同一 stableId 并发请求合并为一次远端读取；失败/无内嵌封面记 negative cache；
//    远端读取带小并发上限（避免滚动列表把 SMB 单连接打爆）。
//  - 成功返回 ArtworkImage，缓存落盘仍由 ArtworkManager 负责（唯一缓存入口）。
//

import Foundation

/// 远端字节读取能力（生产 = SMBClient / WebDAVClient；测试注入 mock）。
protocol RemoteArtworkReading: Sendable {
    func read(offset: Int64, length: Int) async throws -> Data
}

// MARK: - 并发闸门

/// 小并发上限信号量（actor 隔离；远程封面读取用）。
private actor RemoteArtworkConcurrencyGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(limit, 1)
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            active = max(active - 1, 0)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

// MARK: - 服务

actor RemoteEmbeddedArtworkService {
    static let shared = RemoteEmbeddedArtworkService()

    /// ID3v2 标签体上限（4 MiB）。
    static let maxID3TagBodySize = 4 * 1024 * 1024
    /// FLAC PICTURE 块体上限（8 MiB）。
    static let maxFLACPictureBodySize = 8 * 1024 * 1024
    /// FLAC 元数据块遍历上限（防畸形文件无限推进）。
    static let maxFLACMetadataBlocks = 512
    /// 单次远端 read 的分块上限（256 KiB；大标签/图片分块读）。
    static let maxReadChunkSize = 256 * 1024
    /// 同时进行的远端读取上限。
    static let maxConcurrentReads = 2

    typealias ReaderFactory = @Sendable (Track) async -> (any RemoteArtworkReading)?

    private let customReaderFactory: ReaderFactory?
    private let gate = RemoteArtworkConcurrencyGate(limit: RemoteEmbeddedArtworkService.maxConcurrentReads)
    private var inFlight: [String: Task<ArtworkImage?, Never>] = [:]
    private var negativeCache: Set<String> = []
    private var smbClients: [String: SMBClient] = [:]
    private var webDAVClients: [String: WebDAVClient] = [:]

    init(readerFactory: ReaderFactory? = nil) {
        customReaderFactory = readerFactory
    }

    /// 取曲目内嵌封面（唯一公开入口）。失败/无封面 → nil（调用方回退占位图标）。
    func artwork(for track: Track) async -> ArtworkImage? {
        let stableId = track.stableId
        if negativeCache.contains(stableId) { return nil }
        if let existing = inFlight[stableId] { return await existing.value }

        let task = Task { await self.computeArtwork(for: track) }
        inFlight[stableId] = task
        let result = await task.value
        inFlight[stableId] = nil
        if result == nil {
            negativeCache.insert(stableId)
        }
        return result
    }

    /// 单曲失效（如强制刷新封面）：允许重新远端读取。
    func invalidate(stableId: String) {
        negativeCache.remove(stableId)
    }

    /// 清空 negative cache（目录刷新 / 设置变更时使用）。
    func invalidateAll() {
        negativeCache.removeAll()
    }

    // MARK: - 内部流程

    private func computeArtwork(for track: Track) async -> ArtworkImage? {
        guard let reader = await makeReader(for: track) else { return nil }
        let ext = ((track.remotePath ?? track.path) as NSString).pathExtension.lowercased()
        await gate.acquire()
        defer { Task { await gate.release() } }
        return await Self.readEmbeddedArtwork(using: reader, fileExtension: ext)
    }

    private func makeReader(for track: Track) async -> (any RemoteArtworkReading)? {
        if let customReaderFactory {
            return await customReaderFactory(track)
        }
        if track.isSMB { return smbReader(for: track) }
        if track.isWebDAV { return webDAVReader(for: track) }
        return nil
    }

    private func smbReader(for track: Track) -> (any RemoteArtworkReading)? {
        guard let serverID = track.smbServerId,
              let uuid = UUID(uuidString: serverID),
              let rawRemote = track.remotePath
        else { return nil }
        let normalizedRemote = WebDAVCacheLayout.normalize(rawRemote)
        let server = SMBSettingsStore().load().servers.first { $0.id == uuid }
        guard let server,
              let path = SMBIdentity.shareRelativePath(share: server.share, remotePath: normalizedRemote),
              !path.isEmpty
        else { return nil }

        let client: SMBClient
        if let cached = smbClients[serverID] {
            client = cached
        } else {
            guard let configuration = try? server.makeConnectionConfiguration() else { return nil }
            let password = SMBCredentialStore().resolvedPassword(input: "", for: server)
            let created = SMBClient(configuration: configuration, password: password)
            smbClients[serverID] = created
            client = created
        }
        return SMBArtworkReader(client: client, path: path)
    }

    private func webDAVReader(for track: Track) -> (any RemoteArtworkReading)? {
        guard let serverID = track.webdavServerId,
              let uuid = UUID(uuidString: serverID),
              let rawRemote = track.remotePath
        else { return nil }
        let remotePath = WebDAVCacheLayout.normalize(rawRemote)
        guard !remotePath.isEmpty,
              let server = WebDAVSettingsStore().load().servers.first(where: { $0.id == uuid })
        else { return nil }

        let client: WebDAVClient
        if let cached = webDAVClients[serverID] {
            client = cached
        } else {
            let password = (try? WebDAVCredentialStore().loadPassword(for: uuid)) ?? nil ?? ""
            guard let config = try? WebDAVSettingsValidator.makeConfig(server),
                  let created = try? WebDAVClient(config: config, password: password)
            else { return nil }
            webDAVClients[serverID] = created
            client = created
        }
        return WebDAVArtworkReader(client: client, remotePath: remotePath)
    }

    // MARK: - 解析（只读标签字节）

    static func readEmbeddedArtwork(
        using reader: any RemoteArtworkReading,
        fileExtension: String
    ) async -> ArtworkImage? {
        switch fileExtension {
        case "mp3":
            return await readMp3Artwork(using: reader)
        case "flac":
            return await readFlacArtwork(using: reader)
        default:
            return nil
        }
    }

    /// MP3：读 10 字节 ID3v2 头 → 按 synchsafe size 读标签体（封顶 4 MiB）→ 既有解析链。
    private static func readMp3Artwork(using reader: any RemoteArtworkReading) async -> ArtworkImage? {
        guard let header = await read(reader, offset: 0, length: ID3v2Reader.headerSize),
              header.count == ID3v2Reader.headerSize,
              let bodySize = ID3v2Reader.headerBodySize(header),
              bodySize > 0, bodySize <= maxID3TagBodySize
        else { return nil }
        guard let body = await read(reader, offset: Int64(ID3v2Reader.headerSize), length: bodySize),
              body.count == bodySize
        else { return nil }

        var tagData = Data(capacity: header.count + body.count)
        tagData.append(header)
        tagData.append(body)
        guard let tag = ID3v2Reader.parse(tagData) else { return nil }
        for candidate in ID3ArtworkExtractor.apicImageDataCandidates(from: tag.frames) {
            if let image = validatedImage(from: candidate) { return image }
        }
        return nil
    }

    /// FLAC：读 fLaC magic → 逐块读 4 字节块头；跳过非 PICTURE 块体（只推进 offset），
    /// 命中 PICTURE（type 6）才读块体（封顶 8 MiB）→ 既有 FLACPictureParser。
    private static func readFlacArtwork(using reader: any RemoteArtworkReading) async -> ArtworkImage? {
        guard let magic = await read(reader, offset: 0, length: FLACPictureParser.streamMagic.count),
              magic == FLACPictureParser.streamMagic
        else { return nil }
        var offset = Int64(FLACPictureParser.streamMagic.count)
        for _ in 0 ..< maxFLACMetadataBlocks {
            guard let blockHeader = await read(reader, offset: offset, length: FLACPictureParser.blockHeaderSize),
                  blockHeader.count == FLACPictureParser.blockHeaderSize
            else { return nil }
            let isLast = (blockHeader[0] & 0x80) != 0
            let blockType = blockHeader[0] & 0x7F
            let blockLength = Int(blockHeader[1]) << 16 | Int(blockHeader[2]) << 8 | Int(blockHeader[3])
            offset += Int64(FLACPictureParser.blockHeaderSize)

            if blockType == FLACPictureParser.pictureBlockType {
                guard blockLength > 0, blockLength <= maxFLACPictureBodySize else { return nil }
                guard let body = await read(reader, offset: offset, length: blockLength),
                      body.count == blockLength
                else { return nil }
                if let imageData = FLACPictureParser.pictureImageData(inPictureBody: body),
                   let image = validatedImage(from: imageData) {
                    return image
                }
            }
            offset += Int64(blockLength)
            if isLast { return nil }
        }
        return nil
    }

    /// 分块读指定区间（单次 read ≤ maxReadChunkSize）；EOF 提前结束。
    private static func read(
        _ reader: any RemoteArtworkReading,
        offset: Int64,
        length: Int
    ) async -> Data? {
        guard offset >= 0, length >= 0 else { return nil }
        var result = Data()
        result.reserveCapacity(length)
        var cursor = offset
        var remaining = length
        while remaining > 0 {
            if Task.isCancelled { return nil }
            let requestLength = min(remaining, maxReadChunkSize)
            guard let chunk = try? await reader.read(offset: cursor, length: requestLength) else { return nil }
            if chunk.isEmpty { break }
            let taken = Data(chunk.prefix(requestLength))
            result.append(taken)
            cursor += Int64(taken.count)
            remaining -= taken.count
            if taken.count < requestLength { break }
        }
        return result
    }

    private static func validatedImage(from data: Data) -> ArtworkImage? {
        guard ScrapeLogic.validateCoverData(data) else { return nil }
        return ArtworkImage(data: data)
    }
}

// MARK: - 远端读取适配

private struct SMBArtworkReader: RemoteArtworkReading {
    let client: SMBClient
    let path: String

    func read(offset: Int64, length: Int) async throws -> Data {
        try await client.read(at: path, offset: offset, length: length)
    }
}

private struct WebDAVArtworkReader: RemoteArtworkReading {
    let client: WebDAVClient
    let remotePath: String

    func read(offset: Int64, length: Int) async throws -> Data {
        try await client.read(remotePath: remotePath, offset: offset, length: length)
    }
}
