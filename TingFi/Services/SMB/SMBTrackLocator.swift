//
//  SMBTrackLocator.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-4 · SMB 曲目（已入库 track 行）的播放解析实现（2026-12-22）。
//
//  - 统一入口仍是 WebDAVTrackLocator（按 track.source 分派到本文件的 SMB 实现）。
//  - 缓存 / 下载 / 闸门 / 元数据回填全部复用既有唯一实现：
//    WebDAVCacheStore(smbDefaultRootURL)、SMBCacheDownload（与浏览页共用）、
//    WebDAVDownloadGate、WebDAVTrackLocator.refreshMetadataAndReturnPlayableTrack。
//  - 缓存命中直接返回本地缓存 URL；未命中用 SMBClient 下载（凭据走 SMBCredentialStore，
//    guest 空串）→ .part → commit → LRU 淘汰。热路径（命中且 durationMs 非空）不解析音频。
//  - 绝不把 remotePath 当本地路径；本文件不触发任何写回远端动作。
//

import Foundation

enum SMBTrackLocatorError: Error, Equatable, Sendable {
    /// 行缺少合法 server id / remotePath，或设置里已无该服务器。
    case invalidTrack
}

/// SMB 下载能力（生产 = SMBClient actor；测试注入 mock）。
protocol SMBFileDownloading: Sendable {
    func download(
        remotePath: String,
        to localURL: URL,
        progress: (@Sendable (Int64, Int64) -> Bool)?
    ) async throws
}

extension SMBClient: SMBFileDownloading {}

/// SMB 浏览客户端能力（生产 = SMBClient actor；测试注入 mock；复用下载与列举协议）。
protocol SMBBrowserClient: SMBFileDownloading, SMBLibraryListing {
    func listDirectory(path: String) async throws -> [SMBEntry]
}

extension SMBClient: SMBBrowserClient {}

/// 缓存下载共享实现（浏览页 SMBBrowserModel 与播放解析共用；禁两份下载落盘实现）。
enum SMBCacheDownload {
    struct Request: Sendable {
        let baseURL: URL
        let cacheRemotePath: String
        let smbRemotePath: String
        let expectedSize: Int64?
        let offlineRetain: Bool
    }

    struct Result: Sendable {
        let url: URL
        let size: Int64
    }

    static func downloadToCache(
        client: any SMBFileDownloading,
        cache: WebDAVCacheStore,
        request: Request,
        progress: (@Sendable (Int64, Int64) -> Bool)? = nil
    ) async throws -> Result {
        let relativePath = WebDAVCacheLayout.relativePath(
            baseURL: request.baseURL,
            remotePath: request.cacheRemotePath
        )
        let (partURL, finalURL) = try await cache.prepare(
            baseURL: request.baseURL,
            remotePath: request.cacheRemotePath
        )
        do {
            try await client.download(remotePath: request.smbRemotePath, to: partURL, progress: progress)
            try Task.checkCancellation()
            let size = request.expectedSize ?? fileSize(at: partURL) ?? 0
            try await cache.commit(
                part: partURL,
                final: finalURL,
                relativePath: relativePath,
                size: size,
                offlineRetained: request.offlineRetain
            )
            return Result(url: finalURL, size: size)
        } catch {
            try? FileManager.default.removeItem(at: partURL)
            if error is CancellationError { throw error }
            if let smbError = error as? SMBError, smbError == .cancelled { throw CancellationError() }
            throw error
        }
    }

    private static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return nil }
        return size
    }
}

/// SMB 播放解析所需的 App 级环境（同一进程共享 cache / gate 不变量同 WebDAVPlaybackEnvironment）。
struct SMBPlaybackEnvironment: Sendable {
    let settings: SMBSettings
    let cache: WebDAVCacheStore
    let gate: WebDAVDownloadGate
    let credentials: SMBCredentialStore
    let cacheLimitBytes: Int64
    let offlineRetain: Bool
    let makeDownloader: @Sendable (SMBServer, String) throws -> any SMBFileDownloading

    init(
        settings: SMBSettings,
        cache: WebDAVCacheStore,
        gate: WebDAVDownloadGate = WebDAVPlaybackEnvironment.sharedGate,
        credentials: SMBCredentialStore = SMBCredentialStore(),
        cacheLimitBytes: Int64 = WebDAVSettings.defaultCacheLimitBytes,
        offlineRetain: Bool = false,
        makeDownloader: @escaping @Sendable (SMBServer, String) throws -> any SMBFileDownloading
            = SMBPlaybackEnvironment.makeDefaultDownloader
    ) {
        self.settings = settings
        self.cache = cache
        self.gate = gate
        self.credentials = credentials
        self.cacheLimitBytes = cacheLimitBytes
        self.offlineRetain = offlineRetain
        self.makeDownloader = makeDownloader
    }

    static func makeDefaultDownloader(server: SMBServer, password: String) throws -> any SMBFileDownloading {
        let configuration = try server.makeConnectionConfiguration()
        return SMBClient(configuration: configuration, password: password)
    }

    /// 进程级共享实例（**不变量**：同进程只有一个 SMB WebDAVCacheStore 负责写 index.json，
    /// 且与 WebDAV 共用同一个 WebDAVDownloadGate）。设置每次现读（改 rootPath / 缓存上限即时生效）。
    private static let sharedCache = WebDAVCacheStore(rootURL: WebDAVCacheStore.smbDefaultRootURL())

    static func live(defaults: UserDefaults = .standard) -> SMBPlaybackEnvironment {
        let webDAVSettings = WebDAVSettingsStore(defaults: defaults).load()
        return SMBPlaybackEnvironment(
            settings: SMBSettingsStore(defaults: defaults).load(),
            cache: sharedCache,
            gate: WebDAVPlaybackEnvironment.sharedGate,
            credentials: SMBCredentialStore(),
            cacheLimitBytes: webDAVSettings.cacheLimitBytes,
            offlineRetain: webDAVSettings.offlineRetain
        )
    }
}

enum SMBTrackLocator {
    /// 播放链路统一解析（WebDAVTrackLocator.resolveForPlayer 的 SMB 分派目标）。
    static func resolveForPlayer(
        _ track: Track,
        environment: SMBPlaybackEnvironment = .live(),
        database: DatabaseManager = .shared
    ) async -> WebDAVPlaybackResolution {
        guard track.isSMB else {
            return WebDAVPlaybackResolution(track: track, failureKey: nil, cancelled: false)
        }
        do {
            let resolved = try await ensurePlayableTrack(track, environment: environment, database: database)
            return WebDAVPlaybackResolution(track: resolved, failureKey: nil, cancelled: false)
        } catch is CancellationError {
            return WebDAVPlaybackResolution(track: track, failureKey: nil, cancelled: true)
        } catch {
            AppLog.error(.general, "❌ SMB track resolve failed: \(error)")
            return WebDAVPlaybackResolution(
                track: track,
                failureKey: SMBStrings.errorKey(for: error),
                cancelled: false
            )
        }
    }

    /// 辅助路径（预载 / 交叉淡化 / gapless / 封面）同步入口：仅缓存命中返回缓存 URL，
    /// 未命中返回 nil（不触发下载、不把 remotePath 当本地路径）。
    static func auxiliaryLocalURL(
        for track: Track,
        environment: SMBPlaybackEnvironment = .live()
    ) -> URL? {
        guard let located = locate(track, in: environment) else { return nil }
        return environment.cache.cachedURLIfPresent(
            baseURL: located.baseURL,
            remotePath: located.remotePath
        )
    }

    /// 命中缓存则返回本地文件 URL（不触发网络）。
    static func cachedLocalURL(
        for track: Track,
        environment: SMBPlaybackEnvironment = .live()
    ) async -> URL? {
        guard let located = locate(track, in: environment) else { return nil }
        return await environment.cache.cachedURL(
            baseURL: located.baseURL,
            remotePath: located.remotePath
        )
    }

    /// 确保本地缓存存在并返回可播放 Track（path 改写为本地缓存绝对路径 + 元数据回填）。
    static func ensurePlayableTrack(
        _ track: Track,
        environment: SMBPlaybackEnvironment = .live(),
        database: DatabaseManager = .shared
    ) async throws -> Track {
        guard let located = locate(track, in: environment) else {
            throw SMBTrackLocatorError.invalidTrack
        }
        let initiallyCached = await environment.cache.cachedURL(
            baseURL: located.baseURL,
            remotePath: located.remotePath
        )
        let localURL: URL
        if let initiallyCached {
            localURL = initiallyCached
        } else {
            let server = located.server
            let password = environment.credentials.resolvedPassword(input: "", for: server)
            let downloader = try environment.makeDownloader(server, password)
            let relativePath = WebDAVCacheLayout.relativePath(
                baseURL: located.baseURL,
                remotePath: located.remotePath
            )
            await environment.gate.acquire(relativePath)
            do {
                let result = try await SMBCacheDownload.downloadToCache(
                    client: downloader,
                    cache: environment.cache,
                    request: SMBCacheDownload.Request(
                        baseURL: located.baseURL,
                        cacheRemotePath: located.remotePath,
                        smbRemotePath: located.smbPath,
                        expectedSize: track.fileSize,
                        offlineRetain: environment.offlineRetain
                    )
                )
                localURL = result.url
            } catch {
                await environment.gate.release(relativePath)
                throw error
            }
            await environment.gate.release(relativePath)
            _ = try? await environment.cache.evictIfNeeded(
                limit: environment.cacheLimitBytes,
                protecting: [relativePath]
            )
        }

        // 缓存命中且已有 duration → 无需再解析（热路径零额外 IO）。
        if initiallyCached != nil, track.durationMs != nil {
            var playable = track
            playable.path = localURL.path
            return playable
        }
        return await WebDAVTrackLocator.refreshMetadataAndReturnPlayableTrack(
            track,
            localURL: localURL,
            fileChanged: initiallyCached == nil,
            database: database
        )
    }

    // MARK: - 内部

    struct Located: Equatable, Sendable {
        let server: SMBServer
        let baseURL: URL
        /// 带 share 前缀的规范远端路径（缓存键 / stableId 口径）。
        let remotePath: String
        /// 相对共享根的明文路径（SMBClient 参数口径）。
        let smbPath: String
    }

    static func locate(_ track: Track, in environment: SMBPlaybackEnvironment) -> Located? {
        guard track.isSMB,
              let serverID = track.smbServerId,
              let serverUUID = UUID(uuidString: serverID),
              let server = environment.settings.servers.first(where: { $0.id == serverUUID }),
              let baseURL = SMBIdentity.baseURL(for: server)
        else { return nil }
        let remotePath = WebDAVCacheLayout.normalize(track.remotePath ?? track.path)
        guard !remotePath.isEmpty,
              let smbPath = SMBIdentity.shareRelativePath(share: server.share, remotePath: remotePath)
        else { return nil }
        return Located(
            server: server,
            baseURL: baseURL,
            remotePath: remotePath,
            smbPath: smbPath
        )
    }
}
