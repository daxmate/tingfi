//
//  WebDAVBrowserModel.swift
//  TingFi
//
//  网络曲库 T1 一期 · 远程浏览与播放（2026-12-11）。
//
//  口径：
//  - 只读浏览：PROPFIND 列目录；不入库（不写 tracks / albums），播放历史不强制。
//  - 点文件 = 先整段下载到本地缓存（`Caches/WebDAV/...`），再把 `file://` URL
//    交给既有播放入口 `PlayerEngine.playTrack`。**不改 PlaybackSourceRoute 判据**
//    （路由由文件扩展名决定，WebDAV 只是换了 URL 来源）。
//  - 队列 = 当前目录的音频列表；起播后按顺序后台预取其余条目（并发 ≤3），
//    让「下一首」尽量在用户点到之前落盘。
//  - 下载中可取消；失败按 401 / 404 / 超时 / 空间不足分类给文案 key。
//
//  @MainActor：所有 UI 可观察状态都在主线程；网络 / 磁盘在 actor 里。
//

import Foundation
import Observation

@MainActor
@Observable
final class WebDAVBrowserModel {
    struct RowState: Equatable {
        var downloadedBytes: Int64 = 0
        var totalBytes: Int64?
        var isDownloading = false
        var errorKey: String?
    }

    private(set) var server: WebDAVServer
    private var settings: WebDAVSettings
    private let credentials: WebDAVCredentialStore
    private let cache: WebDAVCacheStore
    private let baseURL: URL?
    private let settingsStore = WebDAVSettingsStore()

    private var client: WebDAVClient?
    private var downloader: WebDAVDownloader?
    private var scrapeService: WebDAVScrapeService?
    private var password: String?
    private var pathStack: [String] = []
    private var playTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?

    private(set) var entries: [WebDAVEntry] = []
    private(set) var isLoading = false
    private(set) var errorKey: String?
    private(set) var rowStates: [String: RowState] = [:]
    private(set) var cacheBytes: Int64 = 0
    private(set) var connected = false
    private(set) var isLibraryIndexing = false
    private(set) var indexSummary: WebDAVLibraryScanSummary?
    private(set) var indexErrorKey: String?
    /// 当前目录中「在入库根目录内且曲库命中」的行（按 entry.href 键）——右键菜单 / 时长列共用。
    private(set) var libraryTracks: [String: Track] = [:]

    init(
        server: WebDAVServer,
        settings: WebDAVSettings,
        cache: WebDAVCacheStore,
        credentials: WebDAVCredentialStore = WebDAVCredentialStore()
    ) {
        self.server = server
        self.settings = settings
        self.cache = cache
        self.credentials = credentials
        baseURL = try? WebDAVPath.normalizeBaseURL(server.serverURL)
        pathStack = RemoteLibraryRootPath.pathStack(server.rootPath)
    }

    var currentPath: String {
        pathStack.last ?? ""
    }

    var canGoUp: Bool { !pathStack.isEmpty }

    var displayPath: String {
        currentPath.isEmpty ? server.displayName : currentPath
    }

    // MARK: - 目录

    func connectAndLoad() async {
        await reload()
        refreshLibraryIndex()
    }

    // MARK: - 入库（WebDAV 曲目 → 本地曲库）

    /// 是否已配置入库根目录。
    var libraryIndexEnabled: Bool {
        !(WebDAVLibraryRoot.normalize(server.libraryRootPath) ?? "").isEmpty
    }

    /// 以当前浏览目录作为入库根目录（`server.libraryRootPath` 持久化；空 = 取消入库）。
    func setLibraryRoot(_ path: String?) {
        let normalized = WebDAVLibraryRoot.normalizedForStorage(path ?? "")
        var document = settings
        guard let index = document.servers.firstIndex(where: { $0.id == server.id }) else { return }
        document.servers[index].libraryRootPath = normalized
        do {
            try settingsStore.save(document)
            settings = document
            server = document.servers[index]
        } catch {
            indexErrorKey = "webdav_error_invalid"
            return
        }
        NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged(server: server)
        indexSummary = nil
        refreshLibraryTrackCache()
        refreshLibraryIndex()
    }

    /// 手动刷新入库目录（扫描 → 落库 → 广播曲库刷新）。同一时刻只跑一份。
    func refreshLibraryIndex() {
        guard libraryIndexEnabled, let base = baseURL else { return }
        indexTask?.cancel()
        indexTask = Task { [weak self] in
            guard let self else { return }
            isLibraryIndexing = true
            indexErrorKey = nil
            defer { isLibraryIndexing = false }
            do {
                let client = try await ensureClient()
                let indexer = WebDAVLibraryIndexer(
                    server: server,
                    baseURL: base,
                    client: client,
                    database: .shared
                )
                indexSummary = try await indexer.scan()
                refreshLibraryTrackCache()
                NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            } catch is CancellationError {
                // 新一次刷新或离开页面：保持现状
            } catch {
                indexErrorKey = WebDAVErrorPresentation.messageKey(for: error)
            }
        }
    }

    func reload() async {
        guard baseURL != nil else { errorKey = "webdav_error_invalid"; return }
        isLoading = true
        errorKey = nil
        defer { isLoading = false }
        do {
            let client = try await ensureClient()
            entries = try await client.list(path: currentPath)
            connected = true
            let current = self.entries
            // 已缓存条目标记完成态（不进下载队列）
            for entry in current where !entry.isDirectory {
                let path = remotePath(for: entry)
                if await cache.isCached(baseURL: baseURL!, remotePath: path) {
                    var state = rowStates[entry.id] ?? RowState()
                    state.isDownloading = false
                    state.totalBytes = entry.contentLength
                    state.downloadedBytes = entry.contentLength ?? 0
                    rowStates[entry.id] = state
                }
            }
            cacheBytes = await cache.totalSize()
            refreshLibraryTrackCache()
        } catch is CancellationError {
            return
        } catch {
            errorKey = WebDAVErrorPresentation.messageKey(for: error)
        }
    }

    func open(_ entry: WebDAVEntry) async {
        guard entry.isDirectory else { return }
        let path = remotePath(for: entry)
        pathStack.append(path)
        await reload()
    }

    func goUp() async {
        guard !pathStack.isEmpty else { return }
        pathStack.removeLast()
        await reload()
    }

    func clearError() {
        errorKey = nil
    }

    // MARK: - 播放

    func play(_ entry: WebDAVEntry, engine: PlayerEngine) {
        guard !entry.isDirectory else {
            Task { await open(entry) }
            return
        }
        playTask?.cancel()
        prefetchTask?.cancel()
        prefetchTask = nil

        let entryID = entry.id
        rowStates[entryID] = RowState(
            downloadedBytes: 0,
            totalBytes: entry.contentLength,
            isDownloading: true,
            errorKey: nil
        )
        errorKey = nil

        playTask = Task { [weak self] in
            guard let self else { return }
            do {
                let downloader = try await ensureDownloader()
                let remote = remotePath(for: entry)
                let downloadedURL = try await downloader.download(
                    entry: entry,
                    remotePath: remote,
                    offlineRetained: settings.offlineRetain
                ) { [weak self] written, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        var state = rowStates[entryID] ?? RowState()
                        state.downloadedBytes = written
                        state.totalBytes = total ?? state.totalBytes
                        rowStates[entryID] = state
                    }
                }
                try Task.checkCancellation()
                guard let selected = makeTrack(entry: entry, fileURL: downloadedURL) else { return }
                let queue = audioQueue()
                rowStates[entryID] = RowState(
                    downloadedBytes: entry.contentLength ?? 0,
                    totalBytes: entry.contentLength,
                    isDownloading: false,
                    errorKey: nil
                )
                await enforceCacheLimit(protecting: remote)
                await engine.playTrack(selected, queue: queue)
                prefetchRemaining(excluding: entry)
            } catch is CancellationError {
                var state = rowStates[entryID] ?? RowState()
                state.isDownloading = false
                rowStates[entryID] = state
            } catch {
                rowStates[entryID] = RowState(
                    downloadedBytes: 0,
                    totalBytes: entry.contentLength,
                    isDownloading: false,
                    errorKey: WebDAVErrorPresentation.messageKey(for: error)
                )
            }
        }
    }

    /// 下一首播放：先下载到缓存（沿用单流闸门与行内进度），完成后插入当前播放之后（不立刻播放）。
    func playNext(_ entry: WebDAVEntry, engine: PlayerEngine) {
        guard entry.kind == .audio else { return }
        let entryID = entry.id
        rowStates[entryID] = RowState(
            downloadedBytes: 0,
            totalBytes: entry.contentLength,
            isDownloading: true,
            errorKey: nil
        )
        errorKey = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let downloader = try await ensureDownloader()
                let remote = remotePath(for: entry)
                let downloadedURL = try await downloader.download(
                    entry: entry,
                    remotePath: remote,
                    offlineRetained: settings.offlineRetain
                ) { [weak self] written, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        var state = rowStates[entryID] ?? RowState()
                        state.downloadedBytes = written
                        state.totalBytes = total ?? state.totalBytes
                        rowStates[entryID] = state
                    }
                }
                try Task.checkCancellation()
                guard let track = makeTrack(entry: entry, fileURL: downloadedURL) else { return }
                rowStates[entryID] = RowState(
                    downloadedBytes: entry.contentLength ?? 0,
                    totalBytes: entry.contentLength,
                    isDownloading: false,
                    errorKey: nil
                )
                await enforceCacheLimit(protecting: remote)
                engine.insertNext(track)
            } catch is CancellationError {
                var state = rowStates[entryID] ?? RowState()
                state.isDownloading = false
                rowStates[entryID] = state
            } catch {
                rowStates[entryID] = RowState(
                    downloadedBytes: 0,
                    totalBytes: entry.contentLength,
                    isDownloading: false,
                    errorKey: WebDAVErrorPresentation.messageKey(for: error)
                )
            }
        }
    }

    /// 离开页面 / 换曲时取消播放与预取下载。
    /// **故意不取消 indexTask**：入库是全局曲库操作，离开浏览页也要跑完（进行中的 task
    /// 持有 self，模型不会被提前释放）；新一次刷新会在 refreshLibraryIndex 里取消旧扫描。
    func cancelPlayback() {
        playTask?.cancel()
        playTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        for (key, var state) in rowStates where state.isDownloading {
            state.isDownloading = false
            rowStates[key] = state
        }
    }

    func rowState(for entry: WebDAVEntry) -> RowState? {
        rowStates[entry.id]
    }

    // MARK: - 条目身份 / 入库状态

    /// 条目稳定身份（复用 WebDAVLibraryIdentity 唯一实现；与入库行 / 播放 Track 同一口径）。
    func stableID(for entry: WebDAVEntry) -> String? {
        guard let base = baseURL else { return nil }
        return WebDAVEntryIdentity.stableID(for: entry, baseURL: base, currentPath: currentPath)
    }

    /// 当前目录中入库命中的曲库行（未命中 / 根外 / 未启用入库 → nil）。
    func libraryTrack(for entry: WebDAVEntry) -> Track? {
        libraryTracks[entry.id]
    }

    /// 条目入库状态（未启用 / 根外 / 根内未入库 / 已入库）。
    func libraryState(for entry: WebDAVEntry) -> RemoteLibraryEntryState {
        guard let base = baseURL, let root = WebDAVLibraryRoot.normalize(server.libraryRootPath), !root.isEmpty else {
            return .unavailable
        }
        let remote = WebDAVEntryIdentity.remotePath(for: entry, baseURL: base, currentPath: currentPath)
        return RemoteLibraryEntryMembership.state(
            libraryRoot: root,
            remotePath: remote,
            hasLibraryTrack: libraryTracks[entry.id] != nil
        )
    }

    /// 重建当前目录的曲库命中缓存（reload / 入库扫描 / 刮削改名后调用）。
    func refreshLibraryTrackCache() {
        var map: [String: Track] = [:]
        guard libraryIndexEnabled, let base = baseURL else {
            libraryTracks = map
            return
        }
        let root = server.libraryRootPath
        for entry in entries where WebDAVPath.isPlayableAudio(name: entry.displayName, isDirectory: entry.isDirectory) {
            let remote = WebDAVEntryIdentity.remotePath(for: entry, baseURL: base, currentPath: currentPath)
            guard WebDAVLibraryRoot.contains(remotePath: remote, root: root) else { continue }
            let stableID = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote)
            if let track = try? DatabaseManager.shared.getTrack(byStableId: stableID) {
                map[entry.id] = track
            }
        }
        libraryTracks = map
    }

    // MARK: - 刮削写回

    /// 单曲候选搜索（下载到缓存 → 读当前标签 → 三源搜索，源顺序 = 设置）。
    func scrapeCandidates(for entry: WebDAVEntry) async throws -> WebDAVScrapeSearchResult {
        let service = try await ensureScrapeService()
        return try await service.searchCandidates(
            entry: entry,
            remotePath: remotePath(for: entry)
        )
    }

    /// 用户选定候选 → 写标签（按设置模板改名）→ 写回服务器并刷新缓存映射。
    func writeScraped(
        candidate: ScrapeCandidate,
        searchResult: WebDAVScrapeSearchResult
    ) async throws -> WebDAVScrapeWriteResult {
        let service = try await ensureScrapeService()
        let result = try await service.writeSelectedCandidate(candidate, searchResult: searchResult)
        migrateLibraryRowAfterSuccessfulWriteBack(result)
        return result
    }

    /// 整批刮削当前目录（不递归）；进度回调在 MainActor 上派发。
    func scrapeBatch(
        progress: @escaping @MainActor @Sendable (WebDAVScrapeBatchProgress) -> Void
    ) async throws -> [WebDAVScrapeBatchResult] {
        let service = try await ensureScrapeService()
        let batchEnabled = DeleteSettings.load().scrapingBatchEnabled
        let results = try await service.runBatch(
            entries: entries,
            currentPath: currentPath,
            batchEnabled: batchEnabled,
            progress: progress
        )
        for result in results where result.status == "written" {
            migrateLibraryRowAfterSuccessfulWriteBack(
                originalRemotePath: result.originalRemotePath,
                finalRemotePath: result.finalRemotePath,
                renamed: result.finalRemotePath != nil && result.finalRemotePath != result.originalRemotePath
            )
        }
        return results
    }

    // MARK: - 刮削改名 → 库行连续性

    /// 写回成功后（仅成功路径）按新 remotePath 迁移库行 stableId / path / remote_path 及
    /// 关联表；失败 / 回滚路径不迁移（与缓存 rekey 语义一致）。
    private func migrateLibraryRowAfterSuccessfulWriteBack(_ result: WebDAVScrapeWriteResult) {
        migrateLibraryRowAfterSuccessfulWriteBack(
            originalRemotePath: result.originalRemotePath,
            finalRemotePath: result.finalRemotePath,
            renamed: result.renamed
        )
    }

    private func migrateLibraryRowAfterSuccessfulWriteBack(
        originalRemotePath: String,
        finalRemotePath: String?,
        renamed: Bool
    ) {
        guard renamed, let finalRemotePath, let base = baseURL else { return }
        do {
            guard let newStableId = try WebDAVLibraryRename.applySuccessfulRename(
                baseURL: base,
                oldRemotePath: originalRemotePath,
                newRemotePath: finalRemotePath
            ) else { return }
            Task { [weak self] in
                guard let self else { return }
                if let cached = await cache.cachedURL(baseURL: base, remotePath: finalRemotePath),
                   let row = try? DatabaseManager.shared.getTrack(byStableId: newStableId) {
                    _ = await WebDAVTrackLocator.refreshMetadataAndReturnPlayableTrack(
                        row,
                        localURL: cached,
                        fileChanged: true,
                        database: .shared
                    )
                }
                refreshLibraryTrackCache()
                NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            }
        } catch {
            AppLog.warn(.scrape, "⚠️ [WebDAV 刮削] 库行改名迁移失败: \(error)")
        }
    }

    // MARK: - 队列 / 预取

    /// 当前目录全部音频（队列口径；未下载的条目也先占位，预取会在后台补齐）。
    private func audioQueue() -> [Track] {
        let root = cache.rootURL
        let base = baseURL ?? URL(fileURLWithPath: "/")
        return WebDAVPath.audioFiles(in: entries).compactMap { entry in
            let url = WebDAVCacheLayout.fileURL(
                root: root,
                baseURL: base,
                remotePath: remotePath(for: entry)
            )
            return makeTrack(entry: entry, fileURL: url)
        }
    }

    /// 起播后顺序预取其余音频（闸门保证并发 ≤3；单流由闸门按 key 串行）。
    private func prefetchRemaining(excluding played: WebDAVEntry) {
        let remaining = WebDAVPath.audioFiles(in: entries).filter { $0.id != played.id }
        guard !remaining.isEmpty else { return }
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            guard let downloader = try? await ensureDownloader() else { return }
            for entry in remaining {
                if Task.isCancelled { return }
                let path = remotePath(for: entry)
                if await cache.isCached(baseURL: baseURL ?? URL(fileURLWithPath: "/"), remotePath: path) {
                    continue
                }
                _ = try? await downloader.download(
                    entry: entry,
                    remotePath: path,
                    offlineRetained: settings.offlineRetain
                ) { _, _ in }
                await enforceCacheLimit(protecting: nil)
            }
        }
    }

    /// 下载完成后按上限做 LRU 淘汰（正在播放的条目受保护；离线保留永不淘汰）。
    private func enforceCacheLimit(protecting relativePath: String?) async {
        var protected: Set<String> = []
        if let relativePath {
            protected.insert(relativePath)
        }
        _ = try? await cache.evictIfNeeded(
            limit: settings.cacheLimitBytes,
            protecting: protected
        )
        cacheBytes = await cache.totalSize()
    }

    // MARK: - 构建

    private func ensureClient() async throws -> WebDAVClient {
        if let client { return client }
        let config = try WebDAVSettingsValidator.makeConfig(server)
        let secret = (try? credentials.loadPassword(for: server.id)) ?? nil
        let client = try WebDAVClient(config: config, password: secret ?? "")
        self.password = secret
        self.client = client
        return client
    }

    private func ensureScrapeService() async throws -> WebDAVScrapeService {
        if let scrapeService { return scrapeService }
        guard let base = baseURL else { throw WebDAVError.invalidURL }
        let client = try await ensureClient()
        let downloader = try await ensureDownloader()
        let writeBack = WebDAVWriteBackService(channel: client, cache: cache, baseURL: base)
        let offlineRetained = settings.offlineRetain
        let service = WebDAVScrapeService(
            baseURL: base,
            writeBack: writeBack,
            download: { entry, remotePath in
                try await downloader.download(
                    entry: entry,
                    remotePath: remotePath,
                    offlineRetained: offlineRetained
                ) { _, _ in }
            }
        )
        scrapeService = service
        return service
    }

    private func ensureDownloader() async throws -> WebDAVDownloader {
        if let downloader { return downloader }
        let config = try WebDAVSettingsValidator.makeConfig(server)
        let secret: String
        if let password {
            secret = password
        } else {
            secret = (try? credentials.loadPassword(for: server.id)) ?? nil ?? ""
            self.password = secret
        }
        let downloader = try WebDAVDownloader(
            config: config,
            password: secret,
            cache: cache,
            gate: WebDAVDownloadGate(limit: 3)
        )
        self.downloader = downloader
        return downloader
    }

    func remotePath(for entry: WebDAVEntry) -> String {
        guard let base = baseURL else { return entry.displayName }
        return WebDAVPath.remotePath(for: entry, basePath: base.path, currentPath: currentPath)
    }

    private func makeTrack(entry: WebDAVEntry, fileURL: URL) -> Track? {
        guard let base = baseURL else { return nil }
        let remote = remotePath(for: entry)
        let stableID = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote)
        return WebDAVPlayback.makeTrack(
            displayName: entry.displayName,
            stableID: stableID,
            fileURL: fileURL,
            fileSize: entry.contentLength
        )
    }
}
