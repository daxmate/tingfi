//
//  WebDAVTrackLocator.swift
//  TingFi
//
//  WebDAV 曲目（已入库的 track 行）的**唯一解析入口**（2026-12-22）。
//
//  - 本地行：继续走 LibraryRoot.absoluteURL(forStoredPath:)（本文件不改本地语义）。
//  - WebDAV 行：server 配置 + 缓存命中（WebDAVCacheStore）/ 缓存缺失时 WebDAVDownloader
//    下载（Keychain 凭据）→ 返回本地缓存 URL（`file://`），后续播放路由完全复用既有
//    PlaybackSourceRoute 判据（不改判据）。
//  - 下载 / 命中后回填元数据（AudioMetadataParser.parseMetadata）：只在字段为空或文件
//    变更时更新，不覆盖用户刮削结果（规则在 DatabaseManager.backfillWebDAVTrackMetadata）。
//  - 缓存被淘汰后再次播放 → cachedURL 未命中 → 自动重下（与 WebDAVBrowserModel 同语义）。
//

import Foundation

extension Track {
    /// 是否 WebDAV 来源（唯一判据转发，供全仓读取）。
    var isWebDAV: Bool {
        TrackSourceRules.isWebDAV(source: source)
    }

    /// 是否 SMB 来源（唯一判据转发）。
    var isSMB: Bool {
        TrackSourceRules.isSMB(source: source)
    }

    /// 是否网络曲库来源（WebDAV 或 SMB）——播放解析 / 来源徽标 / 本地路径兜底的统一判据。
    var isNetworkLibrary: Bool {
        TrackSourceRules.isNetwork(source: source)
    }
}

/// 播放解析所需的 App 级环境（设置 / 缓存 / 凭据 / 下载闸门）。
struct WebDAVPlaybackEnvironment: Sendable {
    let settings: WebDAVSettings
    let cache: WebDAVCacheStore
    let gate: WebDAVDownloadGate
    let credentials: WebDAVCredentialStore

    init(
        settings: WebDAVSettings,
        cache: WebDAVCacheStore,
        gate: WebDAVDownloadGate = WebDAVDownloadGate(limit: 3),
        credentials: WebDAVCredentialStore = WebDAVCredentialStore()
    ) {
        self.settings = settings
        self.cache = cache
        self.gate = gate
        self.credentials = credentials
    }

    /// 进程级共享实例（**不变量**：同进程只有一个 WebDAVCacheStore 负责写 index.json，
    /// 且只有一个 WebDAVDownloadGate 统一限流 —— 每次拍脑袋新建会并发写同一索引丢更新、
    /// 下载闸门各算各的导致重复下载）。设置每次现读（用户改缓存上限/离线保留即时生效）。
    private static let sharedCache = WebDAVCacheStore(rootURL: WebDAVCacheStore.defaultRootURL())
    /// 进程级共享下载闸门（WebDAV / SMB 共用同一限流实例）。
    static let sharedGate = WebDAVDownloadGate(limit: 3)
    private static let sharedCredentials = WebDAVCredentialStore()

    /// 生产装配：当前设置文档 + 进程共享缓存 / 闸门 / 凭据。
    static func live(defaults: UserDefaults = .standard) -> WebDAVPlaybackEnvironment {
        WebDAVPlaybackEnvironment(
            settings: WebDAVSettingsStore(defaults: defaults).load(),
            cache: sharedCache,
            gate: sharedGate,
            credentials: sharedCredentials
        )
    }
}

/// 播放解析结果（给 PlayerEngine 两个平台的统一出口）。
struct WebDAVPlaybackResolution: Sendable {
    let track: Track
    /// 失败时的文案 key（nil = 成功 / 取消）。取消时 `cancelled` 为 true。
    let failureKey: String?
    let cancelled: Bool
}

enum WebDAVTrackLocator {
    /// 播放链路统一解析：本地行原样返回；WebDAV 行确保本地缓存 + 回填元数据；
    /// 失败捕获成文案 key（不抛错，调用方负责用户可见失败通道）。
    static func resolveForPlayer(
        _ track: Track,
        environment: WebDAVPlaybackEnvironment = .live()
    ) async -> WebDAVPlaybackResolution {
        if track.isSMB {
            return await SMBTrackLocator.resolveForPlayer(track)
        }
        guard track.isWebDAV else {
            return WebDAVPlaybackResolution(track: track, failureKey: nil, cancelled: false)
        }
        do {
            let resolved = try await ensurePlayableTrack(track, environment: environment)
            return WebDAVPlaybackResolution(track: resolved, failureKey: nil, cancelled: false)
        } catch is CancellationError {
            return WebDAVPlaybackResolution(track: track, failureKey: nil, cancelled: true)
        } catch {
            AppLog.error(.general, "❌ WebDAV track resolve failed: \(error)")
            return WebDAVPlaybackResolution(
                track: track,
                failureKey: WebDAVErrorPresentation.messageKey(for: error),
                cancelled: false
            )
        }
    }

    /// 辅助路径（预载 / 交叉淡化 / gapless / 封面）用的同步本地 URL 唯一入口：
    /// 本地行 → LibraryRoot（行为零变化）；WebDAV 行 → 仅当缓存已命中返回缓存 URL，
    /// 未命中返回 nil（调用方优雅跳过/降级，绝不把 remotePath 当本地路径，也不触发下载）。
    static func auxiliaryLocalURL(
        for track: Track,
        environment: WebDAVPlaybackEnvironment = .live()
    ) -> URL? {
        if track.isSMB {
            return SMBTrackLocator.auxiliaryLocalURL(for: track)
        }
        guard track.isWebDAV else {
            return LibraryRoot.absoluteURL(forStoredPath: track.path)
        }
        guard let located = locate(track, in: environment) else { return nil }
        return environment.cache.cachedURLIfPresent(
            baseURL: located.baseURL,
            remotePath: located.remotePath
        )
    }

    /// 只读辅助路径的「带存在校验」版本（歌词对齐 / 内嵌读取等不触发下载的场景）：
    /// 本地行 → LibraryRoot（行为不变）；WebDAV 行 → 仅缓存命中（复用 auxiliaryLocalURL），
    /// 且本地文件确实存在才返回。
    /// - Parameter environment: nil = 生产默认（仅 WebDAV 行才解析 .live()，本地行零额外读设置）。
    static func existingLocalURL(
        for track: Track,
        environment: WebDAVPlaybackEnvironment? = nil
    ) -> URL? {
        guard !track.path.isEmpty else { return nil }
        let url: URL?
        if track.isNetworkLibrary {
            url = auxiliaryLocalURL(for: track, environment: environment ?? .live())
        } else {
            url = LibraryRoot.absoluteURL(forStoredPath: track.path)
        }
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// 命中缓存则返回本地文件 URL（不触发网络）。
    static func cachedLocalURL(
        for track: Track,
        environment: WebDAVPlaybackEnvironment
    ) async -> URL? {
        if track.isSMB {
            return await SMBTrackLocator.cachedLocalURL(for: track)
        }
        guard let located = locate(track, in: environment) else { return nil }
        return await environment.cache.cachedURL(
            baseURL: located.baseURL,
            remotePath: located.remotePath
        )
    }

    /// 确保本地缓存存在并返回「可播放的 Track」：`path` 改写为本地缓存绝对路径，
    /// 元数据（durationMs / title / artist / album…）按回填规则更新。
    static func ensurePlayableTrack(
        _ track: Track,
        environment: WebDAVPlaybackEnvironment,
        database: DatabaseManager = .shared
    ) async throws -> Track {
        if track.isSMB {
            return try await SMBTrackLocator.ensurePlayableTrack(track, database: database)
        }
        guard let located = locate(track, in: environment) else {
            throw WebDAVTrackLocatorError.invalidTrack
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
            let config = try WebDAVSettingsValidator.makeConfig(server)
            let password = ((try? environment.credentials.loadPassword(for: server.id)) ?? nil) ?? ""
            let downloader = try WebDAVDownloader(
                config: config,
                password: password,
                cache: environment.cache,
                gate: environment.gate
            )
            let entry = WebDAVEntry(
                href: located.remotePath,
                displayName: (located.remotePath as NSString).lastPathComponent,
                isDirectory: false,
                contentLength: track.fileSize,
                lastModified: modificationDate(fromMicros: track.modificationDate),
                contentType: nil
            )
            localURL = try await downloader.download(
                entry: entry,
                remotePath: located.remotePath,
                offlineRetained: environment.settings.offlineRetain
            ) { _, _ in }
            _ = try? await environment.cache.evictIfNeeded(
                limit: environment.settings.cacheLimitBytes,
                protecting: [
                    WebDAVCacheLayout.relativePath(
                        baseURL: located.baseURL,
                        remotePath: located.remotePath
                    ),
                ]
            )
        }

        // 缓存命中且已有 duration → 无需再解析（热路径零额外 IO）。
        if initiallyCached != nil, track.durationMs != nil {
            var playable = track
            playable.path = localURL.path
            return playable
        }
        return await refreshMetadataAndReturnPlayableTrack(
            track,
            localURL: localURL,
            fileChanged: initiallyCached == nil,
            database: database
        )
    }

    /// 元数据解析 + DB 回填（唯一实现；播放解析与刮削后刷新共用）。
    static func refreshMetadataAndReturnPlayableTrack(
        _ track: Track,
        localURL: URL,
        fileChanged: Bool,
        database: DatabaseManager
    ) async -> Track {
        let metadata = try? await AudioMetadataParser.parseMetadata(from: localURL)
        let stableId = track.stableId
        var updated: Track?
        if let metadata {
            updated = try? database.backfillNetworkTrackMetadata(
                stableId: stableId,
                metadata: metadata,
                fileChanged: fileChanged
            )
        }
        var playable = updated ?? track
        playable.path = localURL.path
        return playable
    }

    // MARK: - 内部

    private struct Located {
        let server: WebDAVServer
        let baseURL: URL
        let remotePath: String
    }

    private static func locate(
        _ track: Track,
        in environment: WebDAVPlaybackEnvironment
    ) -> Located? {
        guard track.isWebDAV,
              let serverID = track.webdavServerId,
              let serverUUID = UUID(uuidString: serverID),
              let server = environment.settings.servers.first(where: { $0.id == serverUUID }),
              let baseURL = try? WebDAVPath.normalizeBaseURL(server.serverURL)
        else { return nil }
        let rawPath = track.remotePath ?? track.path
        let remotePath = WebDAVCacheLayout.normalize(rawPath)
        guard !remotePath.isEmpty else { return nil }
        return Located(server: server, baseURL: baseURL, remotePath: remotePath)
    }

    private static func modificationDate(fromMicros micros: Int64?) -> Date? {
        micros.map { Date(timeIntervalSince1970: Double($0) / 1_000_000) }
    }
}

// MARK: - 刮削改名后的库行迁移（唯一入口）

/// WebDAV 刮削改名（remotePath 变 → stableId 变）后的库行连续性迁移。
/// 复用既有 `DatabaseManager.migrateTrackStableIdAndPath`（DB 四表引用 + 文件侧引用
/// 唯一入口），再把 remote_path / path 更新为新远端路径。失败/回滚路径不调用
/// （与写回缓存 rekey 语义一致：写回成功才迁移）。
enum WebDAVLibraryRename {
    /// - Returns: 新 stableId；旧行不存在 → nil（无操作）。
    @discardableResult
    static func applySuccessfulRename(
        baseURL: URL,
        oldRemotePath: String,
        newRemotePath: String,
        database: DatabaseManager = .shared
    ) throws -> String? {
        guard let mapping = WebDAVLibraryIdentity.renameRemapping(
            baseURL: baseURL,
            oldRemotePath: oldRemotePath,
            newRemotePath: newRemotePath
        ) else {
            return WebDAVLibraryIdentity.stableID(baseURL: baseURL, remotePath: newRemotePath)
        }
        let normalizedNew = WebDAVCacheLayout.normalize(newRemotePath)
        guard try database.getTrack(byStableId: mapping.old) != nil else { return nil }
        try database.migrateTrackStableIdAndPath(
            oldStableId: mapping.old,
            newStableId: mapping.new,
            newPath: normalizedNew
        )
        try database.updateWebDAVRemotePath(stableId: mapping.new, remotePath: normalizedNew)
        AppLog.info(.db, "🔁 [WebDAV 入库] 改名迁移 \(mapping.old) -> \(mapping.new)")
        return mapping.new
    }
}
