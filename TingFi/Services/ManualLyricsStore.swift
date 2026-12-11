//
//  ManualLyricsStore.swift
//  TingFi
//
//  自制歌词（用户粘贴 / 搜索选中 / 生成草稿后确认保存）的**磁盘唯一入口**（T4 批 2C）。
//
//  ════════════════════════════════════════════════════════════════════════════
//  为什么从 LyricsManager 抽出来
//  ════════════════════════════════════════════════════════════════════════════
//  自制歌词此前只有 `LyricsManager` 私有函数读写（`getManualLyricsDirectory` /
//  `saveManualLyricsToDisk` / `loadManualOverridesFromDisk` …）。把自制歌词纳入局域网同步
//  后，**同步层（会话线程，同步 API）也必须读/写同一批文件** —— 若它自己再拼一遍目录与
//  文件名，就是「同一语义两处手工维护」（判定见 PROJECT_RULES tingfi.md「共享语义唯一入口」）。
//  故目录/文件名/读写/枚举全部收到这里，LyricsManager 与同步层都只走本类型。
//
//  布局与既有行为**逐字节不变**：
//  - 新位置：iOS = `.qqplayer/lyrics/manual/{stableId}.json`；macOS = `<App Support>/TingFiMac/Lyrics/{stableId}.json`
//    （由 `LibraryRoot.manualLyricsDirectoryURL` 决定，本文件不拼字面量）
//  - 旧位置（只读兼容）：`<Documents>/Lyrics/` 与 `<Documents>/lyrics-manual/`
//  - 文件内容 = 裸 `Lyrics` JSON；键 = 本端 stableId（**端内身份，永不上线**）
//
//  线程：仅文件 IO、无共享可变状态；实例可并发使用（`@unchecked Sendable` 与
//  `AlignedLyricsStore` 同口径）。
//

import Foundation

/// 一条自制歌词记录（枚举输出，纯值）。
struct ManualLyricsEntry: Equatable, Sendable {
    /// 本端歌曲 stableId（文件名主键）。
    var stableId: String
    /// 磁盘文件 URL。
    var fileURL: URL
    /// 文件字节数。
    var size: Int64
    /// 文件修改时间（毫秒 since 1970）——**自制歌词的更新时间口径**（同步冲突按它判新旧）。
    var mtimeMs: Int64
}

/// 自制歌词库（`{stableId}.json`）的**唯一入口**：路径 / 读 / 写 / 删 / 枚举。
struct ManualLyricsStore: Sendable {
    enum StoreError: Error, Equatable {
        /// stableId 非法（空 / 含路径分隔符 / 点段）——绝不拿它拼文件名。
        case invalidStableId
        /// 目录不可解析（无 Documents / App Support 根且未注入）
        case directoryUnavailable(String)
        /// 磁盘写入 / 移动失败
        case ioFailure(String)
    }

    /// 生产默认实例（跟随 `LyricsManager.manualLyricsDirectoryOverride` 与 `LibraryRoot`）。
    static let shared = ManualLyricsStore()

    /// 只用系统 FM（FileManager 非 Sendable，不入存储属性；本类型的 Sendable 由编译器实证）。
    private var fileManager: FileManager { .default }
    /// 目录来源（测试注入用）。
    /// 缺省 = 生产解析：测试 override 优先，其次 `LibraryRoot.manualLyricsDirectoryURL`。
    private let directoryProvider: @Sendable () -> URL?
    /// 是否生产解析（决定旧位置只读兼容是否生效；显式注入目录时 = false）。
    private let isProductionDirectory: Bool

    /// - Parameter directoryProvider: 显式目录来源（nil = 跟随生产规则）。
    ///   用闭包而不是缓存 URL：`LyricsManager.manualLyricsDirectoryOverride` 是运行期可改的
    ///   测试缝（`LyricsManager.shared` 只构造一次），缓存目录会让 override 静默失效。
    init(directoryProvider: (@Sendable () -> URL?)? = nil) {
        self.isProductionDirectory = directoryProvider == nil
        // 生产解析用**零捕获**的函数引用：@Sendable 闭包不许捕 FileManager（非 Sendable）。
        // 注入了 fileManager 的调用方必然同时注入 directoryProvider（测试口径），
        // 生产实例一律走 .default，行为不变。
        self.directoryProvider = directoryProvider ?? Self.productionDirectory
    }

    /// 生产目录解析（运行期读 LyricsManager.manualLyricsDirectoryOverride，不缓存）。
    private static func productionDirectory() -> URL? {
        LyricsManager.manualLyricsDirectoryOverride
            ?? LibraryRoot.manualLyricsDirectoryURL()
    }

    // MARK: 目录

    /// 新位置目录（懒建；解析失败 = nil）。
    var directory: URL? {
        guard let dir = directoryProvider() else { return nil }
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 旧位置（只读兼容）：`Documents/Lyrics/`、`Documents/lyrics-manual/`。
    /// 迁移器未跑到 / 搬迁失败时，用户的自制歌词不能因此看不见（写入一律落新位置）。
    var legacyDirectories: [URL] {
        // 注入了目录（测试 / 显式）时只认注入目录，与改动前行为一致。
        guard isProductionDirectory else { return [] }
        guard LyricsManager.manualLyricsDirectoryOverride == nil else { return [] }
        guard let documentsURL = LibraryRoot.documentsRootURL(fileManager: fileManager) else {
            return []
        }
        return [
            documentsURL.appendingPathComponent(LibraryRoot.lyricsDirectoryName, isDirectory: true),
            documentsURL.appendingPathComponent("lyrics-manual", isDirectory: true),
        ]
    }

    /// stableId → 库内文件 URL（nil = 目录不可解析或 stableId 非法）。
    func fileURL(forStableId stableId: String) -> URL? {
        guard Self.isValidStableId(stableId), let directory else { return nil }
        return directory.appendingPathComponent("\(stableId).json")
    }

    /// stableId 合法性（防路径穿越）：非空、非点段、不含 `/` 与 `\\`。
    static func isValidStableId(_ stableId: String) -> Bool {
        guard !stableId.isEmpty, stableId != ".", stableId != ".." else { return false }
        return !stableId.contains("/") && !stableId.contains("\\")
    }

    // MARK: 读 / 写 / 删

    /// 读取原始字节（新位置优先，旧位置只读兜底；不存在 = nil）。
    func readData(forStableId stableId: String) throws -> Data? {
        guard let url = try existingFileURL(forStableId: stableId) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw StoreError.ioFailure("\(stableId): \(error)")
        }
    }

    /// 原子写入（覆盖同名）。
    func write(_ data: Data, forStableId stableId: String) throws {
        guard let url = fileURL(forStableId: stableId) else {
            throw Self.isValidStableId(stableId)
                ? StoreError.directoryUnavailable(stableId)
                : StoreError.invalidStableId
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw StoreError.ioFailure("\(stableId): \(error)")
        }
    }

    /// 删除（新旧位置都删：旧位置残留不能让「清除自制歌词」变成表面成功；幂等）。
    func delete(forStableId stableId: String) throws {
        guard let url = fileURL(forStableId: stableId) else {
            throw Self.isValidStableId(stableId)
                ? StoreError.directoryUnavailable(stableId)
                : StoreError.invalidStableId
        }
        var targets = [url]
        for legacy in legacyDirectories {
            targets.append(legacy.appendingPathComponent("\(stableId).json"))
        }
        for target in targets where fileManager.fileExists(atPath: target.path) {
            do {
                try fileManager.removeItem(at: target)
            } catch {
                throw StoreError.ioFailure("\(stableId): \(error)")
            }
        }
    }

    /// 是否已有该歌的自制歌词（新位置优先，旧位置兼容）。
    func contains(forStableId stableId: String) -> Bool {
        (try? existingFileURL(forStableId: stableId)) != nil
    }

    // MARK: 同步安装

    /// 安装同步通道收到的自制歌词：原子落位到新位置，并**把文件 mtime 设成对端给的更新时间**
    /// （更新的唯一口径 = mtime；两端因此对「谁更新」给出一致答案）。
    func install(_ data: Data, forStableId stableId: String, updatedAtMs: Int64) throws {
        try write(data, forStableId: stableId)
        guard let url = fileURL(forStableId: stableId) else {
            throw Self.isValidStableId(stableId)
                ? StoreError.directoryUnavailable(stableId)
                : StoreError.invalidStableId
        }
        let date = Date(timeIntervalSince1970: Double(updatedAtMs) / 1000)
        do {
            try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        } catch {
            // mtime 设不上不影响内容正确性（下一步对账会把本端当「更新」重新推一次，收敛）；
            // 但必须留痕，不静默。
            throw StoreError.ioFailure("\(stableId): 设置更新时间失败: \(error)")
        }
    }

    // MARK: 枚举

    /// 全库条目（按 stableId 升序，确定性；非 `.json` / 非法文件名跳过）。
    /// 含旧位置（只读兼容）；同一 stableId 新位置权威。
    func entries() -> [ManualLyricsEntry] {
        var byStableId: [String: ManualLyricsEntry] = [:]
        for dir in [directory].compactMap({ $0 }) + legacyDirectories {
            for entry in Self.entries(in: dir, fileManager: fileManager) where byStableId[entry.stableId] == nil {
                byStableId[entry.stableId] = entry
            }
        }
        return byStableId.values.sorted { $0.stableId < $1.stableId }
    }

    /// 单条记录（不存在 = nil）。
    func entry(forStableId stableId: String) -> ManualLyricsEntry? {
        guard let url = try? existingFileURL(forStableId: stableId) else { return nil }
        let values = try? url.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        )
        guard values?.isRegularFile != false else { return nil }
        return ManualLyricsEntry(
            stableId: stableId,
            fileURL: url,
            size: Int64(values?.fileSize ?? 0),
            mtimeMs: Self.milliseconds(from: values?.contentModificationDate)
        )
    }

    /// 该歌的更新时间（毫秒）；没有该歌 → nil。
    func updatedAtMs(forStableId stableId: String) -> Int64? {
        guard let url = try? existingFileURL(forStableId: stableId) else { return nil }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        guard let date = values?.contentModificationDate else { return nil }
        return Self.milliseconds(from: date)
    }

    /// 单目录枚举（新/旧位置共用；零依赖，可单测）。
    static func entries(in directory: URL, fileManager: FileManager) -> [ManualLyricsEntry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        ) else { return [] }
        var result: [ManualLyricsEntry] = []
        for url in urls where url.pathExtension == "json" {
            let stableId = url.deletingPathExtension().lastPathComponent
            guard isValidStableId(stableId) else { continue }
            let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            )
            guard values?.isRegularFile != false else { continue }
            result.append(
                ManualLyricsEntry(
                    stableId: stableId,
                    fileURL: url,
                    size: Int64(values?.fileSize ?? 0),
                    mtimeMs: Self.milliseconds(from: values?.contentModificationDate)
                )
            )
        }
        return result.sorted { $0.stableId < $1.stableId }
    }

    // MARK: 内部

    /// 文件时间 → 毫秒（**四舍五入**，不是截断）。
    /// 为什么：同步安装把 ms 写成 Date、再读回来是浮点，截断会少 1ms ⇒ 两端每次对账都判
    /// 「更新了」而无限重传（收敛性依赖这个往返是精确的）。
    static func milliseconds(from date: Date?) -> Int64 {
        guard let date else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// 新位置优先、旧位置兜底：返回实际存在的那个文件 URL。
    private func existingFileURL(forStableId stableId: String) throws -> URL? {
        guard let url = fileURL(forStableId: stableId) else {
            throw Self.isValidStableId(stableId)
                ? StoreError.directoryUnavailable(stableId)
                : StoreError.invalidStableId
        }
        if fileManager.fileExists(atPath: url.path) { return url }
        for legacy in legacyDirectories {
            let candidate = legacy.appendingPathComponent("\(stableId).json")
            if fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
