//
//  SMBBrowserModel.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 · 浏览页状态机（2026-12-22）。
//
//  口径：
//  - 连接：SMBCredentialStore 取密码（guest 空串）+ server.makeConnectionConfiguration()
//    构造并缓存一个 SMBClient（actor，复用连接）。
//  - 缓存：复用 WebDAVCacheStore（根 Caches/SMB）；remotePath 带 share 前缀（SMBIdentity），
//    不另写 LRU / 索引 / .part 规则。缓存额度 / 离线保留沿用 WebDAVSettingsStore（App 级共用）。
//  - 播放：仅音频；队列 = 当前目录全部音频（SMBBrowserQueue；队列 Track 带网络身份，
//    未下载的曲目切歌时走 SMBTrackLocator 同一条解析链）；缓存命中直接播，否则
//    SMBClient.download 写 .part → store.commit → 交给 PlayerEngine.playTrack。
//    起播后按目录顺序后台预取其余音频（共享下载闸门）。
//  - 下载中可取消（Task 取消）；路径切换（open / goUp）与退出页面取消预取 / 下载任务，
//    不停止已在播的曲目。
//  - @MainActor：UI 可观察状态都在主线程；SMBClient / 缓存 actor 在后台。
//

import Foundation
import Observation

@MainActor
@Observable
final class SMBBrowserModel {
    struct RowState: Equatable {
        var downloadedBytes: Int64 = 0
        var totalBytes: Int64?
        var isDownloading = false
        var errorMessage: String?
    }

    private(set) var server: SMBServer
    private(set) var entries: [SMBEntry] = []
    private(set) var pathStack: [String] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var rowStates: [String: RowState] = [:]
    private(set) var isLibraryIndexing = false
    private(set) var indexSummary: SMBLibraryScanSummary?
    private(set) var indexErrorKey: String?
    /// 当前目录中「在入库根内且曲库命中」的行（按 entry.id 键）——右键菜单 / 时长列共用。
    private(set) var libraryTracks: [String: Track] = [:]

    private let cache: WebDAVCacheStore
    private let credentials: SMBCredentialStore
    private let webDAVSettingsStore = WebDAVSettingsStore()
    private var client: (any SMBBrowserClient)?
    private var playTask: Task<Void, Never>?
    /// 播放/取消代数：防止上一次任务取消后的迟到回调覆盖新状态。
    private var playGeneration = 0
    /// 下一首播放下载任务（按缓存 remotePath 区分）与每次操作的 token，防止迟到回调覆盖新状态。
    private var playNextTasks: [String: Task<Void, Never>] = [:]
    private var playNextTokens: [String: Int] = [:]
    private var playNextTokenCounter = 0
    private var indexTask: Task<Void, Never>?
    /// 起播后按当前目录顺序预取其余音频的任务（每次 play / 路径切换 / 退出都取消旧任务）。
    private var prefetchTask: Task<Void, Never>?
    /// 预取代数：防止取消后的迟到任务继续下载 / 淘汰缓存。
    private var prefetchGeneration = 0

    init(
        server: SMBServer,
        cache: WebDAVCacheStore = WebDAVCacheStore(rootURL: WebDAVCacheStore.smbDefaultRootURL()),
        credentials: SMBCredentialStore = SMBCredentialStore(),
        client: (any SMBBrowserClient)? = nil
    ) {
        self.server = server
        self.cache = cache
        self.credentials = credentials
        self.client = client
        pathStack = RemoteLibraryRootPath.pathStack(server.rootPath)
    }

    // MARK: - 路径状态

    var currentPath: String { pathStack.last ?? "" }

    var canGoUp: Bool { !pathStack.isEmpty }

    /// 面包屑显示：share 前缀 + 当前目录（根 = share）。
    var displayPath: String {
        SMBIdentity.directoryRemotePath(share: server.share, directory: currentPath)
    }

    var baseURL: URL? {
        SMBIdentity.baseURL(for: server)
    }

    func remotePath(for entry: SMBEntry) -> String {
        SMBIdentity.entryRemotePath(share: server.share, directory: currentPath, name: entry.name)
    }

    func stableID(for entry: SMBEntry) -> String? {
        guard let base = baseURL else { return nil }
        return SMBIdentity.stableID(baseURL: base, remotePath: remotePath(for: entry))
    }

    func rowState(for entry: SMBEntry) -> RowState? {
        rowStates[remotePath(for: entry)]
    }

    /// 当前目录中入库命中的曲库行（未命中 / 根外 / 未启用入库 → nil）。
    func libraryTrack(for entry: SMBEntry) -> Track? {
        libraryTracks[entry.id]
    }

    /// 重建当前目录的曲库命中缓存（reload / 入库扫描后调用）。
    func refreshLibraryTrackCache() {
        var map: [String: Track] = [:]
        guard libraryIndexEnabled, baseURL != nil else {
            libraryTracks = map
            return
        }
        for entry in entries where WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: entry.isDirectory) {
            let remote = remotePath(for: entry)
            guard SMBLibraryPlan.contains(remotePath: remote, server: server) else { continue }
            guard let stableID = stableID(for: entry) else { continue }
            if let track = try? DatabaseManager.shared.getTrack(byStableId: stableID) {
                map[entry.id] = track
            }
        }
        libraryTracks = map
    }

    // MARK: - 目录

    func connectAndLoad() async {
        await reload()
        refreshLibraryIndex()
    }

    // MARK: - 入库（SMB 曲目 → 本地曲库）

    /// 是否已启用入库（音乐目录 rootPath 非空；空 = 共享根只浏览）。
    var libraryIndexEnabled: Bool {
        SMBLibraryPlan.isEnabled(server)
    }

    /// 手动刷新入库目录（扫描 → 落库 → 广播曲库刷新）。同一时刻只跑一份。
    func refreshLibraryIndex() {
        guard libraryIndexEnabled, baseURL != nil else { return }
        indexTask?.cancel()
        indexTask = Task { [weak self] in
            guard let self else { return }
            isLibraryIndexing = true
            indexErrorKey = nil
            defer { isLibraryIndexing = false }
            do {
                let client = try ensureClient()
                let indexer = SMBLibraryIndexer(
                    server: server,
                    client: client,
                    database: .shared
                )
                indexSummary = try await indexer.scan()
                refreshLibraryTrackCache()
                NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            } catch is CancellationError {
                // 新一次刷新或离开页面：保持现状
            } catch let smbError as SMBError where smbError == .cancelled {
                // 同上：取消不记错误
            } catch {
                indexErrorKey = SMBStrings.errorKey(for: error)
            }
        }
    }

    func reload() async {
        guard baseURL != nil else {
            error = SMBStrings.message(for: SMBError.invalidAddress)
            return
        }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let client = try ensureClient()
            let listed = try await client.listDirectory(path: currentPath)
            entries = listed
            await refreshCachedRowStates()
            refreshLibraryTrackCache()
        } catch is CancellationError {
            return
        } catch let smbError as SMBError where smbError == .cancelled {
            return
        } catch {
            self.error = SMBStrings.errorMessage(for: error)
        }
    }

    func open(_ entry: SMBEntry) async {
        guard entry.isDirectory else { return }
        cancelPrefetch()
        let next = SMBIdentity.smbPath(directory: currentPath, name: entry.name)
        pathStack.append(next)
        await reload()
    }

    func goUp() async {
        guard !pathStack.isEmpty else { return }
        cancelPrefetch()
        pathStack.removeLast()
        await reload()
    }

    func clearError() {
        error = nil
    }

    // MARK: - 播放

    /// 播放单个音频：队列 = 当前目录全部音频（未下载曲目带网络身份，切歌时由解析器现下）；
    /// 缓存命中直接播，否则下载到缓存后播；起播后后台预取其余音频。
    func play(_ entry: SMBEntry, engine: PlayerEngine) {
        guard !entry.isDirectory,
              WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false)
        else { return }
        guard let base = baseURL else {
            error = SMBStrings.message(for: SMBError.invalidAddress)
            return
        }
        playTask?.cancel()
        cancelPrefetch()
        playGeneration += 1
        let generation = playGeneration
        // 换曲：上一次下载的迟到回调会按代数被丢弃，这里先把它所在行标为未在下载
        for (key, var state) in rowStates where state.isDownloading {
            state.isDownloading = false
            rowStates[key] = state
        }
        let cacheRemote = remotePath(for: entry)
        let smbRemote = SMBIdentity.smbPath(directory: currentPath, name: entry.name)
        // 队列快照（按点击时的目录）：当前目录全部音频，当前曲按 stableId 定位 / 兜底入队。
        let queueTracks = SMBBrowserQueue.queueTracks(
            entries: entries,
            server: server,
            directory: currentPath,
            baseURL: base,
            cacheRoot: cache.rootURL
        )
        // 同一曲目若正在「下一首播放」下载，先取消，避免同路径并发写同一 .part / 行状态。
        playNextTasks[cacheRemote]?.cancel()
        playNextTokens[cacheRemote] = nil
        rowStates[cacheRemote] = RowState(
            downloadedBytes: 0,
            totalBytes: entry.size,
            isDownloading: true,
            errorMessage: nil
        )
        error = nil

        playTask = Task { [weak self] in
            guard let self else { return }
            do {
                let relativePath = WebDAVCacheLayout.relativePath(baseURL: base, remotePath: cacheRemote)
                if let cached = await cache.cachedURL(baseURL: base, remotePath: cacheRemote) {
                    try? await cache.touch(relativePath: relativePath)
                    let stableID = SMBIdentity.stableID(baseURL: base, remotePath: cacheRemote)
                    let track = SMBIdentity.makeTrack(
                        entry: entry,
                        stableID: stableID,
                        fileURL: cached,
                        server: server,
                        remotePath: cacheRemote
                    )
                    guard playGeneration == generation else { return }
                    rowStates[cacheRemote] = RowState(
                        downloadedBytes: entry.size ?? 0,
                        totalBytes: entry.size,
                        isDownloading: false,
                        errorMessage: nil
                    )
                    await enforceCacheLimit(protecting: relativePath)
                    let queue = SMBBrowserQueue.queue(including: track, in: queueTracks)
                    await engine.playTrack(track, queue: queue)
                    if playGeneration == generation {
                        prefetchRemaining(excluding: cacheRemote, protecting: relativePath)
                    }
                    return
                }

                let client = try ensureClient()
                let settings = webDAVSettingsStore.load()
                let result = try await gatedDownload(
                    client: client,
                    request: SMBCacheDownload.Request(
                        baseURL: base,
                        cacheRemotePath: cacheRemote,
                        smbRemotePath: smbRemote,
                        expectedSize: entry.size,
                        offlineRetain: settings.offlineRetain
                    )
                ) { [weak self] written, total in
                    Task { @MainActor [weak self] in
                        guard let self, playGeneration == generation else { return }
                        var state = rowStates[cacheRemote] ?? RowState()
                        state.downloadedBytes = written
                        state.totalBytes = total
                        rowStates[cacheRemote] = state
                    }
                    return true
                }
                let stableID = SMBIdentity.stableID(baseURL: base, remotePath: cacheRemote)
                let track = SMBIdentity.makeTrack(
                    entry: entry,
                    stableID: stableID,
                    fileURL: result.url,
                    server: server,
                    remotePath: cacheRemote
                )
                guard playGeneration == generation else { return }
                rowStates[cacheRemote] = RowState(
                    downloadedBytes: result.size,
                    totalBytes: entry.size ?? result.size,
                    isDownloading: false,
                    errorMessage: nil
                )
                await enforceCacheLimit(protecting: relativePath)
                let queue = SMBBrowserQueue.queue(including: track, in: queueTracks)
                await engine.playTrack(track, queue: queue)
                if playGeneration == generation {
                    prefetchRemaining(excluding: cacheRemote, protecting: relativePath)
                }
            } catch is CancellationError {
                finishCancelledDownload(key: cacheRemote, generation: generation)
            } catch let smbError as SMBError where smbError == .cancelled {
                finishCancelledDownload(key: cacheRemote, generation: generation)
            } catch {
                guard playGeneration == generation else { return }
                rowStates[cacheRemote] = RowState(
                    downloadedBytes: 0,
                    totalBytes: entry.size,
                    isDownloading: false,
                    errorMessage: SMBStrings.errorMessage(for: error)
                )
            }
        }
    }

    /// 下一首播放：先下载到缓存（沿用单流下载与行内进度），完成后插入当前播放之后（不立刻播放）。
    func playNext(_ entry: SMBEntry, engine: PlayerEngine) {
        guard !entry.isDirectory,
              WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false)
        else { return }
        guard let base = baseURL else {
            error = SMBStrings.message(for: SMBError.invalidAddress)
            return
        }
        let cacheRemote = remotePath(for: entry)
        let smbRemote = SMBIdentity.smbPath(directory: currentPath, name: entry.name)
        playNextTasks[cacheRemote]?.cancel()
        playNextTokenCounter += 1
        let token = playNextTokenCounter
        playNextTokens[cacheRemote] = token
        rowStates[cacheRemote] = RowState(
            downloadedBytes: 0,
            totalBytes: entry.size,
            isDownloading: true,
            errorMessage: nil
        )
        error = nil

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if playNextTokens[cacheRemote] == token {
                    playNextTasks[cacheRemote] = nil
                }
            }
            do {
                let relativePath = WebDAVCacheLayout.relativePath(baseURL: base, remotePath: cacheRemote)
                if let cached = await cache.cachedURL(baseURL: base, remotePath: cacheRemote) {
                    try? await cache.touch(relativePath: relativePath)
                    let stableID = SMBIdentity.stableID(baseURL: base, remotePath: cacheRemote)
                    let track = SMBIdentity.makeTrack(
                        entry: entry,
                        stableID: stableID,
                        fileURL: cached,
                        server: server,
                        remotePath: cacheRemote
                    )
                    guard playNextTokens[cacheRemote] == token else { return }
                    rowStates[cacheRemote] = RowState(
                        downloadedBytes: entry.size ?? 0,
                        totalBytes: entry.size,
                        isDownloading: false,
                        errorMessage: nil
                    )
                    await enforceCacheLimit(protecting: relativePath)
                    engine.insertNext(track)
                    return
                }

                let client = try ensureClient()
                let settings = webDAVSettingsStore.load()
                let result = try await gatedDownload(
                    client: client,
                    request: SMBCacheDownload.Request(
                        baseURL: base,
                        cacheRemotePath: cacheRemote,
                        smbRemotePath: smbRemote,
                        expectedSize: entry.size,
                        offlineRetain: settings.offlineRetain
                    )
                ) { [weak self] written, total in
                    Task { @MainActor [weak self] in
                        guard let self, playNextTokens[cacheRemote] == token else { return }
                        var state = rowStates[cacheRemote] ?? RowState()
                        state.downloadedBytes = written
                        state.totalBytes = total
                        rowStates[cacheRemote] = state
                    }
                    return true
                }
                let stableID = SMBIdentity.stableID(baseURL: base, remotePath: cacheRemote)
                let track = SMBIdentity.makeTrack(
                    entry: entry,
                    stableID: stableID,
                    fileURL: result.url,
                    server: server,
                    remotePath: cacheRemote
                )
                guard playNextTokens[cacheRemote] == token else { return }
                rowStates[cacheRemote] = RowState(
                    downloadedBytes: result.size,
                    totalBytes: entry.size ?? result.size,
                    isDownloading: false,
                    errorMessage: nil
                )
                await enforceCacheLimit(protecting: relativePath)
                engine.insertNext(track)
            } catch is CancellationError {
                finishCancelledPlayNext(key: cacheRemote, token: token)
            } catch let smbError as SMBError where smbError == .cancelled {
                finishCancelledPlayNext(key: cacheRemote, token: token)
            } catch {
                guard playNextTokens[cacheRemote] == token else { return }
                rowStates[cacheRemote] = RowState(
                    downloadedBytes: 0,
                    totalBytes: entry.size,
                    isDownloading: false,
                    errorMessage: SMBStrings.errorMessage(for: error)
                )
            }
        }
        playNextTasks[cacheRemote] = task
    }

    /// 取消当前下载 / 预取任务（不停止已在播的曲目）；离开浏览页时调用。
    func cancelPlayback() {
        cancelPrefetch()
        playGeneration += 1
        playTask?.cancel()
        playTask = nil
        for task in playNextTasks.values {
            task.cancel()
        }
        playNextTasks.removeAll()
        playNextTokens.removeAll()
        for (key, var state) in rowStates where state.isDownloading {
            state.isDownloading = false
            rowStates[key] = state
        }
    }

    // MARK: - 内部 · 队列 / 预取

    /// 经共享下载闸门执行下载（同 key 串行 + 全局并发上限；与 SMBTrackLocator / WebDAV 共用同一实例）。
    private func gatedDownload(
        client: any SMBFileDownloading,
        request: SMBCacheDownload.Request,
        progress: (@Sendable (Int64, Int64) -> Bool)?
    ) async throws -> SMBCacheDownload.Result {
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: request.baseURL, remotePath: request.cacheRemotePath)
        let gate = WebDAVPlaybackEnvironment.sharedGate
        await gate.acquire(relativePath)
        do {
            if Task.isCancelled { throw CancellationError() }
            let result = try await SMBCacheDownload.downloadToCache(
                client: client,
                cache: cache,
                request: request,
                progress: progress
            )
            await gate.release(relativePath)
            return result
        } catch {
            await gate.release(relativePath)
            throw error
        }
    }

    /// 起播后按当前目录顺序预取其余音频（跳过已缓存；共享闸门限流，下载走 SMBCacheDownload）。
    /// 不写 rowStates（与 WebDAV 预取同口径：行状态只服务当前播放 / 下一首下载，避免 UI 跳动）；
    /// 单条失败静默跳过（只记 AppLog），不影响播放；每首落盘后按上限淘汰（保护当前播放曲）。
    private func prefetchRemaining(excluding playedRemotePath: String, protecting relativePath: String) {
        cancelPrefetch()
        let generation = prefetchGeneration
        guard let base = baseURL else { return }
        let items = SMBBrowserQueue.prefetchItems(
            entries: entries,
            server: server,
            directory: currentPath,
            excludingRemotePath: playedRemotePath
        )
        guard !items.isEmpty else { return }
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            let offlineRetain = webDAVSettingsStore.load().offlineRetain
            for item in items {
                guard prefetchGeneration == generation, !Task.isCancelled else { return }
                if await cache.isCached(baseURL: base, remotePath: item.cacheRemotePath) { continue }
                guard prefetchGeneration == generation, !Task.isCancelled else { return }
                do {
                    let client = try ensureClient()
                    _ = try await gatedDownload(
                        client: client,
                        request: SMBCacheDownload.Request(
                            baseURL: base,
                            cacheRemotePath: item.cacheRemotePath,
                            smbRemotePath: item.smbRemotePath,
                            expectedSize: item.size,
                            offlineRetain: offlineRetain
                        ),
                        progress: nil
                    )
                } catch is CancellationError {
                    return
                } catch let smbError as SMBError where smbError == .cancelled {
                    return
                } catch {
                    AppLog.warn(.general, "⚠️ [SMB 预取] 跳过 \(item.cacheRemotePath): \(error)")
                    continue
                }
                guard prefetchGeneration == generation, !Task.isCancelled else { return }
                await enforceCacheLimit(protecting: relativePath)
            }
        }
    }

    /// 取消后台预取（代数 +1 → 取消后的迟到任务不再继续下载 / 淘汰）。
    private func cancelPrefetch() {
        prefetchGeneration += 1
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    // MARK: - 内部

    private func finishCancelledDownload(key: String, generation: Int) {
        guard playGeneration == generation, var state = rowStates[key] else { return }
        state.isDownloading = false
        rowStates[key] = state
    }

    private func finishCancelledPlayNext(key: String, token: Int) {
        guard playNextTokens[key] == token, var state = rowStates[key] else { return }
        state.isDownloading = false
        rowStates[key] = state
    }

    private func refreshCachedRowStates() async {
        guard let base = baseURL else { return }
        for entry in entries where !entry.isDirectory {
            let path = remotePath(for: entry)
            guard rowStates[path]?.isDownloading != true else { continue }
            if await cache.isCached(baseURL: base, remotePath: path) {
                rowStates[path] = RowState(
                    downloadedBytes: entry.size ?? 0,
                    totalBytes: entry.size,
                    isDownloading: false,
                    errorMessage: nil
                )
            }
        }
    }

    /// 下载完成后按 WebDAV 设置的上限做 LRU 淘汰（正在播放的条目受保护；离线保留永不淘汰）。
    private func enforceCacheLimit(protecting relativePath: String?) async {
        var protected: Set<String> = []
        if let relativePath {
            protected.insert(relativePath)
        }
        let limit = webDAVSettingsStore.load().cacheLimitBytes
        _ = try? await cache.evictIfNeeded(limit: limit, protecting: protected)
    }

    private func ensureClient() throws -> any SMBBrowserClient {
        if let client { return client }
        let configuration = try server.makeConnectionConfiguration()
        let password = credentials.resolvedPassword(input: "", for: server)
        let client = SMBClient(configuration: configuration, password: password)
        self.client = client
        return client
    }

}
