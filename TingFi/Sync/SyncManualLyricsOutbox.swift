//
//  SyncManualLyricsOutbox.swift
//  TingFi
//
//  T4（批 2C，2026-12-11）自制歌词的**同步投影（outbox）**：把本端 `{stableId}.json`
//  投影成 wire 形态的 `{歌曲 content_hash}.json` 信封文件，供既有内容通道（manifest +
//  文件帧）当作普通文件扫描/发送。
//
//  ════════════════════════════════════════════════════════════════════════════
//  位置与语义
//  ════════════════════════════════════════════════════════════════════════════
//  - 目录：`LibraryRoot.manualLyricsSyncDirectoryURL`（`Documents/.qqplayer/lyrics/manual-sync`
//    / macOS `<App Support>/TingFiMac/lyrics-manual-sync`）。
//  - **派生缓存**，不是真值：真值 = `ManualLyricsStore`（`{stableId}.json` + mtime）。
//    删掉整个目录不会丢任何用户数据；下一次对账会重建（INV-1 的同一判据：真值可重建派生）。
//  - 文件名 = 歌曲 `content_hash`（INV-21）；**本端 stableId 永不出现在文件名里**。
//  - 内容 = `SyncManualLyricsPayload` 信封（原始字节 + 更新时间 + 摘要），确定性编码：
//    「同一个歌词文件 + 同一个 mtime ⇒ 同一个信封字节」——否则每轮对账都会被判成内容不同。
//
//  ════════════════════════════════════════════════════════════════════════════
//  谁负责刷新（只有一个入口）
//  ════════════════════════════════════════════════════════════════════════════
//  `refresh(mapping:)` = **清单生成时**（`SyncManualLyricsManifest.entries`，唯一清单处）
//  与**单条补建时**（`fileURL(forWirePath:)`，推送/服务端取文件前）调用。这样：
//  - 任何保存路径（用户保存 / 同步安装）都不需要各自记得「再写一份 outbox」；
//  - 增量判据 = 已存在且字节相同就不写（会话线程上不做无谓 IO）。
//
//  线程：仅文件 IO，无共享可变状态（`@unchecked Sendable` 与两个 Store 同口径）。
//

import Foundation

/// 自制歌词同步投影（`{content_hash}.json` 信封目录）。
struct SyncManualLyricsOutbox: Sendable {
    /// 一条投影（清单生成输入）。
    struct Entry: Equatable, Sendable {
        /// 歌曲 content_hash（wire 文件名主键）
        var songContentHash: String
        /// 本端歌曲 stableId（单端引用信息，不参与对账）
        var stableId: String
        /// 信封文件 URL
        var fileURL: URL
        /// 信封字节数
        var size: Int64
        /// 信封文件 mtime（毫秒）
        var mtimeMs: Int64
    }

    private let store: ManualLyricsStore
    private let mapping: SyncLyricsContentMapping
    /// 只用系统 FM（理由同 ManualLyricsStore：FileManager 非 Sendable，不入存储属性）。
    private var fileManager: FileManager { .default }
    /// 解析后的投影目录（URL 是 Sendable，构造时定好，不在 @Sendable 闭包里捕 FileManager）。
    private let resolvedDirectory: URL?

    /// - Parameter directory: 显式目录（测试注入）；nil = `LibraryRoot.manualLyricsSyncDirectoryURL`。
    init(
        store: ManualLyricsStore,
        mapping: SyncLyricsContentMapping,
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.store = store
        self.mapping = mapping
        resolvedDirectory = directory ?? LibraryRoot.manualLyricsSyncDirectoryURL(fileManager: fileManager)
    }

    /// 投影目录（懒建；解析失败 = nil）。
    var directory: URL? {
        guard let dir = resolvedDirectory else { return nil }
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: 全量刷新（清单生成唯一入口）

    /// 按真值重建投影：写/更新有对应歌曲的条目，**删掉没有真值的孤儿**（歌删了 / 清除了歌词 /
    /// 没有 content_hash 无法上线）。返回刷新后的条目（按 wire 路径升序）。
    ///
    /// 超限（> `maxLyricsBytes`）的歌词**不参与同步**：不写投影、并删掉旧投影（否则会一直
    /// 推送旧版本）；接收侧把超限计入「丢弃」披露（不静默）。
    @discardableResult
    func refresh() -> [Entry] {
        guard let dir = directory else { return [] }
        var expected: [String: Data] = [:]
        var stableIdByHash: [String: String] = [:]
        for entry in store.entries() {
            guard let hash = mapping.contentHashForStableId(entry.stableId),
                  SyncManualLyricsNamespace.isValidContentHash(hash),
                  entry.size <= Int64(SyncManualLyricsNamespace.maxLyricsBytes),
                  let bytes = try? Data(contentsOf: entry.fileURL),
                  let envelope = try? SyncManualLyricsPayload.encode(
                      lyricsBytes: bytes,
                      updatedAtMs: entry.mtimeMs
                  )
            else { continue }
            // 同一内容多行（重复歌曲）→ 与 aligned 同口径：stableId 升序取首个（确定性）。
            guard expected[hash] == nil else { continue }
            expected[hash] = envelope
            stableIdByHash[hash] = entry.stableId
        }

        // 写/更新（字节相同就不写：会话线程上省 IO，也避免无谓改 mtime）
        for (hash, bytes) in expected {
            let url = dir.appendingPathComponent("\(hash).\(SyncManualLyricsNamespace.fileExtension)")
            if (try? Data(contentsOf: url)) != bytes {
                try? bytes.write(to: url, options: .atomic)
            }
        }
        // 清孤儿（歌没了 / 歌词被清除 / 指纹缺失 / 超限）
        for url in existingFiles(in: dir) {
            let hash = url.deletingPathExtension().lastPathComponent
            if expected[hash] == nil {
                try? fileManager.removeItem(at: url)
            }
        }
        return entries(stableIdByHash: stableIdByHash)
    }

    /// 投影条目（**只读快照**，不触发刷新）。
    func entries() -> [Entry] {
        var stableIdByHash: [String: String] = [:]
        for entry in store.entries() {
            guard let hash = mapping.contentHashForStableId(entry.stableId) else { continue }
            stableIdByHash[hash] = entry.stableId
        }
        return entries(stableIdByHash: stableIdByHash)
    }

    // MARK: 单条补建（取文件前）

    /// wire 路径 → 本端可发送的信封文件 URL（**缺则现建**）。
    /// 推送 / 服务端应答取文件前调用：manifest 已经刷新过时这里是纯命中（不写盘）。
    func fileURL(forWirePath wirePath: String) -> URL? {
        guard let hash = SyncManualLyricsNamespace.songContentHash(fromWirePath: wirePath),
              let dir = directory,
              let stableId = mapping.stableIdForContentHash(hash),
              let source = store.entry(forStableId: stableId),
              source.size <= Int64(SyncManualLyricsNamespace.maxLyricsBytes),
              let bytes = try? Data(contentsOf: source.fileURL),
              let envelope = try? SyncManualLyricsPayload.encode(
                  lyricsBytes: bytes,
                  updatedAtMs: source.mtimeMs
              )
        else { return nil }
        let url = dir.appendingPathComponent("\(hash).\(SyncManualLyricsNamespace.fileExtension)")
        if (try? Data(contentsOf: url)) != envelope {
            guard (try? envelope.write(to: url, options: .atomic)) != nil else { return nil }
        }
        return url
    }

    // MARK: 内部

    private func entries(stableIdByHash: [String: String]) -> [Entry] {
        guard let dir = directory else { return [] }
        var result: [Entry] = []
        for url in existingFiles(in: dir) {
            let hash = url.deletingPathExtension().lastPathComponent
            guard let stableId = stableIdByHash[hash] else { continue }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            result.append(
                Entry(
                    songContentHash: hash,
                    stableId: stableId,
                    fileURL: url,
                    size: Int64(values?.fileSize ?? 0),
                    mtimeMs: ManualLyricsStore.milliseconds(from: values?.contentModificationDate)
                )
            )
        }
        return result.sorted { $0.songContentHash < $1.songContentHash }
    }

    /// 目录内 `.json` 常规文件（非法名跳过）。
    private func existingFiles(in dir: URL) -> [URL] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }
        return urls.filter { url in
            guard url.pathExtension == SyncManualLyricsNamespace.fileExtension else { return false }
            return SyncManualLyricsNamespace.isValidContentHash(
                url.deletingPathExtension().lastPathComponent
            )
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
