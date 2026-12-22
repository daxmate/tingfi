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
//  - 播放：仅音频；缓存命中直接播，否则 SMBClient.download 写 .part → store.commit →
//    交给 PlayerEngine.playTrack。队列 **只含当前曲**（[track]）：SMB 尚无 engine 解析器，
//    避免自动切歌失败；队列 / 预取 / 自动下一首留到 SMB-3。
//  - 下载中可取消（Task 取消）；退出页面只取消下载任务，不停止已在播的曲目。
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

    private let cache: WebDAVCacheStore
    private let credentials: SMBCredentialStore
    private let webDAVSettingsStore = WebDAVSettingsStore()
    private var client: SMBClient?
    private var playTask: Task<Void, Never>?
    /// 播放/取消代数：防止上一次任务取消后的迟到回调覆盖新状态。
    private var playGeneration = 0

    init(
        server: SMBServer,
        cache: WebDAVCacheStore = WebDAVCacheStore(rootURL: WebDAVCacheStore.smbDefaultRootURL()),
        credentials: SMBCredentialStore = SMBCredentialStore()
    ) {
        self.server = server
        self.cache = cache
        self.credentials = credentials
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

    // MARK: - 目录

    func connectAndLoad() async {
        await reload()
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
        let next = SMBIdentity.smbPath(directory: currentPath, name: entry.name)
        pathStack.append(next)
        await reload()
    }

    func goUp() async {
        guard !pathStack.isEmpty else { return }
        pathStack.removeLast()
        await reload()
    }

    func clearError() {
        error = nil
    }

    // MARK: - 播放

    /// 播放单个音频：缓存命中直接构造 Track；否则下载到缓存后播放（队列只含当前曲）。
    func play(_ entry: SMBEntry, engine: PlayerEngine) {
        guard !entry.isDirectory,
              WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false)
        else { return }
        guard let base = baseURL else {
            error = SMBStrings.message(for: SMBError.invalidAddress)
            return
        }
        playTask?.cancel()
        playGeneration += 1
        let generation = playGeneration
        // 换曲：上一次下载的迟到回调会按代数被丢弃，这里先把它所在行标为未在下载
        for (key, var state) in rowStates where state.isDownloading {
            state.isDownloading = false
            rowStates[key] = state
        }
        let cacheRemote = remotePath(for: entry)
        let smbRemote = SMBIdentity.smbPath(directory: currentPath, name: entry.name)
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
                    let track = SMBIdentity.makeTrack(entry: entry, stableID: stableID, fileURL: cached)
                    guard playGeneration == generation else { return }
                    rowStates[cacheRemote] = RowState(
                        downloadedBytes: entry.size ?? 0,
                        totalBytes: entry.size,
                        isDownloading: false,
                        errorMessage: nil
                    )
                    await enforceCacheLimit(protecting: relativePath)
                    await engine.playTrack(track, queue: [track])
                    return
                }

                let client = try ensureClient()
                let settings = webDAVSettingsStore.load()
                let (partURL, finalURL) = try await cache.prepare(baseURL: base, remotePath: cacheRemote)
                do {
                    try await client.download(remotePath: smbRemote, to: partURL) { [weak self] written, total in
                        Task { @MainActor [weak self] in
                            guard let self, playGeneration == generation else { return }
                            var state = rowStates[cacheRemote] ?? RowState()
                            state.downloadedBytes = written
                            state.totalBytes = total
                            rowStates[cacheRemote] = state
                        }
                        return true
                    }
                    try Task.checkCancellation()
                    let size = entry.size ?? Self.fileSize(at: partURL) ?? 0
                    try await cache.commit(
                        part: partURL,
                        final: finalURL,
                        relativePath: relativePath,
                        size: size,
                        offlineRetained: settings.offlineRetain
                    )
                    let stableID = SMBIdentity.stableID(baseURL: base, remotePath: cacheRemote)
                    let track = SMBIdentity.makeTrack(entry: entry, stableID: stableID, fileURL: finalURL)
                    guard playGeneration == generation else { return }
                    rowStates[cacheRemote] = RowState(
                        downloadedBytes: size,
                        totalBytes: entry.size ?? size,
                        isDownloading: false,
                        errorMessage: nil
                    )
                    await enforceCacheLimit(protecting: relativePath)
                    await engine.playTrack(track, queue: [track])
                } catch {
                    try? FileManager.default.removeItem(at: partURL)
                    throw error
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

    /// 取消当前下载任务（不停止已在播的曲目）；离开浏览页时调用。
    func cancelPlayback() {
        playGeneration += 1
        playTask?.cancel()
        playTask = nil
        for (key, var state) in rowStates where state.isDownloading {
            state.isDownloading = false
            rowStates[key] = state
        }
    }

    // MARK: - 内部

    private func finishCancelledDownload(key: String, generation: Int) {
        guard playGeneration == generation, var state = rowStates[key] else { return }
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

    private func ensureClient() throws -> SMBClient {
        if let client { return client }
        let configuration = try server.makeConnectionConfiguration()
        let password = credentials.resolvedPassword(input: "", for: server)
        let client = SMBClient(configuration: configuration, password: password)
        self.client = client
        return client
    }

    private nonisolated static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return nil }
        return size
    }
}
