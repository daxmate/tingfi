//
//  WebDAVCacheStore.swift
//  TingFi
//
//  网络曲库 T1 一期 · 本地缓存（2026-12-11）。
//
//  口径（spike §4.2 + 用户 2026-12-10 拍板）：
//  - 落点：`Caches/WebDAV/<host>-<port>/<sha256(remotePath)>.<ext>`
//    （缓存目录可被系统清理；路径不含明文凭据 / 文件名）。
//  - 下载中写 `<final>.part`，**完成后才原子改名**；命中判定只看 final，
//    `.part` 永不参与命中（防把半截文件当完整文件播）。
//  - LRU（最后访问时间）淘汰；**离线保留条目永不淘汰**；下载中的 `.part`
//    由清理入口单独删除，不进 LRU。
//  - 同一文件单流 + 全局并发上限 2–3：`WebDAVDownloadGate`（纯状态 + actor 排队）。
//
//  纯逻辑（路径 / LRU / 闸门状态）与 IO 分离：都可单测，不依赖网络。
//

import CryptoKit
import Foundation

// MARK: - 路径规则（纯函数）

enum WebDAVCacheLayout {
    /// 索引文件名（缓存根内）。
    static let indexFileName = "index.json"
    /// 进行中后缀（完成才改名）。
    static let partialSuffix = ".part"

    /// `host-port` 目录名。IPv6 的 `:` 用 `_` 代替（目录名安全、可读）。
    static func hostComponent(baseURL: URL) -> String {
        let host = (baseURL.host ?? "unknown").replacingOccurrences(of: ":", with: "_")
        let port = baseURL.port ?? (baseURL.scheme?.lowercased() == "https" ? 443 : 80)
        return "\(host)-\(port)"
    }

    /// 远程相对路径 → 稳定的 sha256 文件名（同一路径恒等；跨设备一致）。
    static func remotePathHash(_ remotePath: String) -> String {
        let normalized = normalize(remotePath)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 扩展名（小写、不含点）；无扩展名返回空串。
    static func fileExtension(remotePath: String) -> String {
        (remotePath as NSString).pathExtension.lowercased()
    }

    /// 缓存内的相对路径（索引键 + 目录布局共用一处）。
    static func relativePath(baseURL: URL, remotePath: String) -> String {
        let hash = remotePathHash(remotePath)
        let ext = fileExtension(remotePath: remotePath)
        let fileName = ext.isEmpty ? hash : "\(hash).\(ext)"
        return "\(hostComponent(baseURL: baseURL))/\(fileName)"
    }

    /// 最终文件 URL（不保证存在）。
    static func fileURL(root: URL, baseURL: URL, remotePath: String) -> URL {
        root.appendingPathComponent(relativePath(baseURL: baseURL, remotePath: remotePath))
    }

    /// 规范化远程路径：去首尾斜杠、NFC 归一（同一首曲子不同输入形式命中同一缓存）。
    static func normalize(_ remotePath: String) -> String {
        remotePath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .precomposedStringWithCanonicalMapping
    }
}

// MARK: - 索引记录

struct WebDAVCacheRecord: Codable, Equatable, Sendable {
    var size: Int64
    /// 最后访问时间（epoch seconds；淘汰顺序唯一依据）
    var lastAccess: TimeInterval
    /// 离线保留（true = LRU / 清理都不删）
    var offlineRetained: Bool
}

// MARK: - LRU 纯逻辑

struct WebDAVEvictionCandidate: Equatable, Sendable {
    let key: String
    let size: Int64
    let lastAccess: TimeInterval
    let offlineRetained: Bool
}

enum WebDAVLRUPlanner {
    static func totalSize(_ records: [String: WebDAVCacheRecord]) -> Int64 {
        records.values.reduce(0) { $0 + max(0, $1.size) }
    }

    /// 超上限时要淘汰的键（从最久未访问开始；跳过离线保留 / 受保护项）。
    /// - 返回空数组 = 当前已在限额内，或只剩不可淘汰项。
    static func evictionKeys(
        records: [String: WebDAVCacheRecord],
        limit: Int64,
        protecting: Set<String> = []
    ) -> [String] {
        var total = totalSize(records)
        guard total > limit else { return [] }

        let candidates = records
            .filter { !$0.value.offlineRetained && !protecting.contains($0.key) }
            .map {
                WebDAVEvictionCandidate(
                    key: $0.key,
                    size: $0.value.size,
                    lastAccess: $0.value.lastAccess,
                    offlineRetained: $0.value.offlineRetained
                )
            }
            .sorted { lhs, rhs in
                if lhs.lastAccess != rhs.lastAccess { return lhs.lastAccess < rhs.lastAccess }
                return lhs.key < rhs.key
            }

        var keys: [String] = []
        for candidate in candidates where total > limit {
            keys.append(candidate.key)
            total -= max(0, candidate.size)
        }
        return keys
    }
}

// MARK: - 并发闸门

/// 闸门纯状态（可单测）：同一 key 单流 + 全局并发上限。
struct WebDAVGateState: Sendable {
    let limit: Int
    private(set) var activeKeys: Set<String> = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    var activeCount: Int { activeKeys.count }

    /// 现在能否拿到（同 key 已活跃 = 不能；已到上限 = 不能）。
    func canAcquire(_ key: String) -> Bool {
        !activeKeys.contains(key) && activeKeys.count < limit
    }

    mutating func acquire(_ key: String) -> Bool {
        guard canAcquire(key) else { return false }
        activeKeys.insert(key)
        return true
    }

    mutating func release(_ key: String) {
        activeKeys.remove(key)
    }
}

/// 异步排队闸门：同 key 串行（第二个调用者等第一个完成），全局最多 `limit` 个。
actor WebDAVDownloadGate {
    private var state: WebDAVGateState
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int = 3) {
        state = WebDAVGateState(limit: limit)
    }

    func acquire(_ key: String) async {
        while !state.canAcquire(key) {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        _ = state.acquire(key)
    }

    func release(_ key: String) {
        state.release(key)
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    var activeCount: Int { state.activeCount }
}

/// 写回后缓存 rekey 结果。
enum WebDAVCacheRekeyOutcome: Equatable, Sendable {
    /// 远端路径未变：原 key 原地更新 size / lastAccess（本地文件归位）
    case updatedInPlace
    /// 远端改名：本地文件搬到新 key 布局，旧 record 删除
    case migrated
    /// 新 key 已被并发缓存占用：不覆盖新条目，只清旧条目
    case newKeyOccupied
}

// MARK: - 缓存存储（actor）

actor WebDAVCacheStore {
    /// 缓存根：`Caches/WebDAV`（iOS = App 沙盒 Caches；macOS = ~/Library/Caches）。
    static func defaultRootURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("WebDAV", isDirectory: true)
    }

    /// SMB 浏览缓存根：`Caches/SMB`（与 WebDAV 分目录；复用同一 store / LRU / 索引实现）。
    static func smbDefaultRootURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SMB", isDirectory: true)
    }

    /// 缓存根（非隔离只读：视图侧拼队列路径不需要 await）。
    nonisolated let rootURL: URL
    private let now: @Sendable () -> Date
    private var index: [String: WebDAVCacheRecord]?

    init(rootURL: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.rootURL = rootURL
        self.now = now
    }

    // MARK: 查询

    func finalURL(baseURL: URL, remotePath: String) -> URL {
        WebDAVCacheLayout.fileURL(root: rootURL, baseURL: baseURL, remotePath: remotePath)
    }

    func partURL(baseURL: URL, remotePath: String) -> URL {
        finalURL(baseURL: baseURL, remotePath: remotePath)
            .appendingPathExtension("part")
    }

    /// 命中 = final 文件存在且非空。`.part` 不在命中范围。
    func cachedURL(baseURL: URL, remotePath: String) -> URL? {
        let url = finalURL(baseURL: baseURL, remotePath: remotePath)
        guard let size = fileSize(at: url), size > 0 else { return nil }
        return url
    }

    func isCached(baseURL: URL, remotePath: String) -> Bool {
        cachedURL(baseURL: baseURL, remotePath: remotePath) != nil
    }

    /// 同步命中查询（供不能 await 的同步资格判定调用点；口径与 `cachedURL` 相同：
    /// final 存在且非空，.part 不算命中）。不读也不改索引，无并发风险。
    nonisolated func cachedURLIfPresent(baseURL: URL, remotePath: String) -> URL? {
        let url = WebDAVCacheLayout.fileURL(root: rootURL, baseURL: baseURL, remotePath: remotePath)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType, type == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0
        else { return nil }
        return url
    }

    func totalSize() -> Int64 {
        ensureIndexLoaded()
        return WebDAVLRUPlanner.totalSize(index ?? [:])
    }

    func record(for relativePath: String) -> WebDAVCacheRecord? {
        ensureIndexLoaded()
        return index?[relativePath]
    }

    // MARK: 写入

    /// 建目录并返回 (part, final)。下载器只写 part，完成后调 `commit`。
    func prepare(baseURL: URL, remotePath: String) throws -> (part: URL, final: URL) {
        let final = finalURL(baseURL: baseURL, remotePath: remotePath)
        try FileManager.default.createDirectory(
            at: final.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return (final.appendingPathExtension("part"), final)
    }

    /// 下载器完成路径：`.part` → 原子改名 + 记索引。
    func commit(
        part: URL,
        final: URL,
        relativePath: String,
        size: Int64,
        offlineRetained: Bool
    ) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: final.path) {
            try manager.removeItem(at: final)
        }
        try manager.moveItem(at: part, to: final)
        ensureIndexLoaded()
        index?[relativePath] = WebDAVCacheRecord(
            size: size,
            lastAccess: now().timeIntervalSince1970,
            offlineRetained: offlineRetained
        )
        try persist()
    }

    /// 访问打点（播放 / 命中时调用；LRU 排序依据）。
    func touch(relativePath: String) throws {
        ensureIndexLoaded()
        guard var record = index?[relativePath] else { return }
        record.lastAccess = now().timeIntervalSince1970
        index?[relativePath] = record
        try persist()
    }

    func setOfflineRetained(_ retained: Bool, relativePath: String) throws {
        ensureIndexLoaded()
        guard var record = index?[relativePath] else { return }
        record.offlineRetained = retained
        index?[relativePath] = record
        try persist()
    }

    func remove(relativePath: String) throws {
        ensureIndexLoaded()
        let final = rootURL.appendingPathComponent(relativePath)
        try? FileManager.default.removeItem(at: final)
        try? FileManager.default.removeItem(at: final.appendingPathExtension("part"))
        index?.removeValue(forKey: relativePath)
        try persist()
    }

    // MARK: 写回后 rekey

    /// 标签写回成功后同步本地缓存映射：
    /// - 不改名：把（被 TagWriter 按模板改名后的）本地文件归位到原 key 布局，更新 size / lastAccess；
    /// - 改名：本地文件搬到新 remotePath 的 key 布局，旧 record 删除（保留 offlineRetained）；
    /// - 新 key 已存在（并发缓存）：**不覆盖**新条目，只清掉旧 key 的陈旧文件 / record（最保守处理）。
    ///
    /// `localFileURL` 是 TagWriter 写完后的实际本地文件（可能已被模板改名，不在 hash 布局上）。
    @discardableResult
    func rekeyAfterTagWrite(
        baseURL: URL,
        oldRemotePath: String,
        newRemotePath: String,
        localFileURL: URL,
        newSize: Int64
    ) throws -> WebDAVCacheRekeyOutcome {
        ensureIndexLoaded()
        let oldRelative = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: oldRemotePath)
        let newRelative = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: newRemotePath)
        let oldURL = rootURL.appendingPathComponent(oldRelative)
        let newURL = rootURL.appendingPathComponent(newRelative)
        let manager = FileManager.default
        let now = now().timeIntervalSince1970
        let oldRecord = index?[oldRelative]

        if oldRelative == newRelative {
            // 不改远端名：本地文件仍需归位（TagWriter 可能已把 hash 文件改成模板文件名）
            if localFileURL.standardizedFileURL != oldURL.standardizedFileURL,
               manager.fileExists(atPath: localFileURL.path) {
                try manager.createDirectory(
                    at: oldURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if manager.fileExists(atPath: oldURL.path) {
                    try manager.removeItem(at: oldURL)
                }
                try manager.moveItem(at: localFileURL, to: oldURL)
            }
            index?[oldRelative] = WebDAVCacheRecord(
                size: max(0, newSize),
                lastAccess: now,
                offlineRetained: oldRecord?.offlineRetained ?? false
            )
            try persist()
            return .updatedInPlace
        }

        let newOccupied = manager.fileExists(atPath: newURL.path) || index?[newRelative] != nil
        if newOccupied {
            // 保守：新 key 已有并发缓存 → 不覆盖；旧远端路径已失效 → 清旧文件与旧 record
            try? manager.removeItem(at: oldURL)
            if isInsideRoot(localFileURL), localFileURL.standardizedFileURL != newURL.standardizedFileURL {
                try? manager.removeItem(at: localFileURL)
            }
            index?.removeValue(forKey: oldRelative)
            try persist()
            return .newKeyOccupied
        }

        try manager.createDirectory(
            at: newURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if manager.fileExists(atPath: localFileURL.path) {
            if localFileURL.standardizedFileURL != newURL.standardizedFileURL {
                try manager.moveItem(at: localFileURL, to: newURL)
            }
        } else if manager.fileExists(atPath: oldURL.path) {
            if oldURL.standardizedFileURL != newURL.standardizedFileURL {
                try manager.moveItem(at: oldURL, to: newURL)
            }
        }
        if oldURL.standardizedFileURL != localFileURL.standardizedFileURL,
           oldURL.standardizedFileURL != newURL.standardizedFileURL {
            try? manager.removeItem(at: oldURL)
        }
        index?.removeValue(forKey: oldRelative)
        index?[newRelative] = WebDAVCacheRecord(
            size: max(0, newSize),
            lastAccess: now,
            offlineRetained: oldRecord?.offlineRetained ?? false
        )
        try persist()
        return .migrated
    }

    /// 写回失败时把被 TagWriter 改名的本地文件归位到原 remotePath 缓存布局（缓存保持原 key，不迁移）。
    /// 原 key 文件仍在（例如原地写标签）则不动；best-effort，不抛错。
    func restoreLocalFileAfterFailedWriteBack(
        baseURL: URL,
        remotePath: String,
        localFileURL: URL
    ) {
        let canonical = finalURL(baseURL: baseURL, remotePath: remotePath)
        guard localFileURL.standardizedFileURL != canonical.standardizedFileURL else { return }
        let manager = FileManager.default
        guard manager.fileExists(atPath: localFileURL.path),
              !manager.fileExists(atPath: canonical.path)
        else { return }
        do {
            try manager.createDirectory(
                at: canonical.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try manager.moveItem(at: localFileURL, to: canonical)
        } catch {
            // best-effort：失败只影响本地缓存命中，不影响已上报的写回失败
        }
    }

    private func isInsideRoot(_ url: URL) -> Bool {
        let root = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    // MARK: 淘汰 / 清理

    /// 超上限按 LRU 淘汰（离线保留 / `protecting` 不淘汰）。返回被删的相对路径。
    @discardableResult
    func evictIfNeeded(limit: Int64, protecting: Set<String> = []) throws -> [String] {
        ensureIndexLoaded()
        let records = index ?? [:]
        let keys = WebDAVLRUPlanner.evictionKeys(records: records, limit: limit, protecting: protecting)
        guard !keys.isEmpty else { return [] }
        for key in keys {
            let url = rootURL.appendingPathComponent(key)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("part"))
            index?.removeValue(forKey: key)
        }
        try persist()
        return keys
    }

    /// 清空缓存。`keepOffline` = true 时保留离线保留条目；`.part` 始终清掉。
    @discardableResult
    func clear(keepOffline: Bool) throws -> (removed: Int, freedBytes: Int64) {
        ensureIndexLoaded()
        var removed = 0
        var freed: Int64 = 0
        for (key, record) in index ?? [:] {
            if keepOffline, record.offlineRetained { continue }
            let url = rootURL.appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
                removed += 1
                freed += max(0, record.size)
            }
            index?.removeValue(forKey: key)
        }
        removeAllPartials()
        try persist()
        return (removed, freed)
    }

    // MARK: 内部

    private func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular
        else { return nil }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    private func ensureIndexLoaded() {
        guard index == nil else { return }
        var loaded: [String: WebDAVCacheRecord] = [:]
        let indexURL = rootURL.appendingPathComponent(WebDAVCacheLayout.indexFileName)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: WebDAVCacheRecord].self, from: data) {
            loaded = decoded
        }
        // 文件被系统清理 / 手动删除 → 索引同步剔除（防“幽灵占用”）。
        for key in loaded.keys where fileSize(at: rootURL.appendingPathComponent(key)) == nil {
            loaded.removeValue(forKey: key)
        }
        index = loaded
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(index ?? [:])
        try data.write(
            to: rootURL.appendingPathComponent(WebDAVCacheLayout.indexFileName),
            options: .atomic
        )
    }

    /// 递归删掉缓存根下所有 `.part`（下载中被取消 / 崩溃的残留）。
    private func removeAllPartials() {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for case let url as URL in enumerator where url.pathExtension == "part" {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
