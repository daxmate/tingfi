//
//  WebDAVLibraryPlan.swift
//  TingFi
//
//  WebDAV 曲库入库（2026-12-22）的**纯逻辑**：来源判定 / 入库根目录规范 /
//  增量计划 / 远端身份（stableId）。无 IO、无 GRDB、无网络，可单测、可命令行 harness。
//
//  为什么单独成文件：
//  - 入库范围判定（libraryRootPath 内才算本服务器曲库）与增量比较规则是同一语义，
//    扫描器 / 设置校验 / UI 展示共用这一份，不得各自实现。
//  - 远端稳定身份沿用 `WebDAVCacheLayout.hostComponent/remotePathHash` 唯一实现
//    （这里只拼 `webdav:<host-port>:<sha256>`，不另造 hash）。
//

import Foundation

/// 曲目来源。
enum TrackSource: String, Sendable, Codable {
    /// 本地曲库文件（默认）。
    case local
    /// WebDAV 服务器曲目（缓存播放；缓存淘汰后自动重下）。
    case webdav
    /// SMB 服务器曲目（入库；缓存播放；缓存淘汰后自动重下）。
    case smb
}

/// 来源判定的唯一规则入口（纯字符串口径，供模型扩展 / 同步排除 / 测试共用）。
enum TrackSourceRules {
    /// 是否 WebDAV 来源（nil / 其它值 = 本地）。
    static func isWebDAV(source: String?) -> Bool {
        (source ?? TrackSource.local.rawValue) == TrackSource.webdav.rawValue
    }

    /// 是否 SMB 来源。
    static func isSMB(source: String?) -> Bool {
        (source ?? TrackSource.local.rawValue) == TrackSource.smb.rawValue
    }

    /// 是否网络曲库来源（WebDAV 或 SMB）——播放解析 / 来源徽标 / 本地路径兜底的统一判据。
    static func isNetwork(source: String?) -> Bool {
        isWebDAV(source: source) || isSMB(source: source)
    }

    static func isLocal(source: String?) -> Bool {
        !isNetwork(source: source)
    }

    /// 是否允许进入局域网同步（文件 / 元数据 / 对账）——服务器曲目行永不进入本地同步。
    static func isSyncable(source: String?) -> Bool {
        isLocal(source: source)
    }
}

// MARK: - 相对目录路径（服务器配置共用）

/// 远端服务器「相对根目录」路径规则（WebDAV 入库根目录 / 音乐目录与 SMB 音乐目录共用同一实现）。
enum RemoteLibraryRootPath {
    /// 规范化用户输入 / 持久化值：去首尾与重复斜杠、丢弃 `.`、NFC 归一。
    /// 含 `..`（可能逃出根）、NUL、绝对地址（UNC / URL scheme / 盘符）→ nil（调用方按非法拒绝，不「顺手修正」）。
    /// 空串 = 未设置（返回 ""，不是 nil）。
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard !trimmed.contains("\0") else { return nil }
        guard !trimmed.hasPrefix("//"), !trimmed.contains("\\"), !trimmed.contains("://") else { return nil }
        if trimmed.count >= 2, trimmed[trimmed.index(trimmed.startIndex, offsetBy: 1)] == ":",
           trimmed.first?.isLetter == true { return nil }
        var segments: [String] = []
        for part in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".":
                continue
            case "..":
                return nil
            default:
                segments.append(String(part))
            }
        }
        return segments.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    /// 持久化 / 展示用的规范形；非法输入回落空串（最保守）。
    static func normalizedForStorage(_ raw: String) -> String {
        normalize(raw) ?? ""
    }

    /// 目录路径 → 浏览状态机的逐级 pathStack（每项都从根起算；空路径 = []）。
    static func pathStack(_ raw: String) -> [String] {
        guard let normalized = normalize(raw), !normalized.isEmpty else { return [] }
        var parts: [String] = []
        return normalized.split(separator: "/").map { part in
            parts.append(String(part))
            return parts.joined(separator: "/")
        }
    }
}

// MARK: - 入库根目录（服务器配置）

/// 服务器「入库根目录」路径规则（相对服务器根的规范路径；空 = 未启用入库）。
enum WebDAVLibraryRoot {
    /// 规范化用户输入 / 持久化值：委托 `RemoteLibraryRootPath.normalize`（唯一实现）。
    static func normalize(_ raw: String) -> String? {
        RemoteLibraryRootPath.normalize(raw)
    }

    /// 持久化 / 展示用的规范形；非法输入回落空串（= 未启用，最保守）。
    static func normalizedForStorage(_ raw: String) -> String {
        RemoteLibraryRootPath.normalizedForStorage(raw)
    }

    /// 该远端路径（已规范化的相对路径）是否落在入库根目录之内。
    static func contains(remotePath: String, root: String) -> Bool {
        guard let root = normalize(root), !root.isEmpty else { return false }
        let path = WebDAVCacheLayout.normalize(remotePath)
        return path == root || path.hasPrefix(root + "/")
    }

    /// 相对入库根目录的路径（不在根内 / root 为空 → nil；根目录自身 → ""）。
    static func relativePath(of remotePath: String, root: String) -> String? {
        guard let root = normalize(root), !root.isEmpty else { return nil }
        let path = WebDAVCacheLayout.normalize(remotePath)
        guard path == root || path.hasPrefix(root + "/") else { return nil }
        return path == root ? "" : String(path.dropFirst(root.count + 1))
    }
}

// MARK: - 远端稳定身份

/// 远端曲目稳定身份：`webdav:<host-component>:<sha256(normalized remotePath)>`。
/// hash 唯一实现 = `WebDAVCacheLayout.remotePathHash`（不得另造）。
enum WebDAVLibraryIdentity {
    static func stableID(hostComponent: String, remotePath: String) -> String {
        "webdav:\(hostComponent):\(WebDAVCacheLayout.remotePathHash(remotePath))"
    }

    static func stableID(baseURL: URL, remotePath: String) -> String {
        stableID(hostComponent: WebDAVCacheLayout.hostComponent(baseURL: baseURL), remotePath: remotePath)
    }

    /// 刮削改名后的 old→new stableId 映射；remotePath 未变（hash 相同）→ nil。
    static func renameRemapping(
        baseURL: URL,
        oldRemotePath: String,
        newRemotePath: String
    ) -> (old: String, new: String)? {
        let host = WebDAVCacheLayout.hostComponent(baseURL: baseURL)
        let oldID = stableID(hostComponent: host, remotePath: oldRemotePath)
        let newID = stableID(hostComponent: host, remotePath: newRemotePath)
        guard oldID != newID else { return nil }
        return (oldID, newID)
    }
}

// MARK: - 增量扫描计划

/// 远端音频文件（扫描器从 PROPFIND 结果映射而来）。
struct WebDAVLibraryRemoteFile: Equatable, Sendable {
    let remotePath: String
    let size: Int64?
    let lastModified: Date?
}

/// 库内既有 WebDAV 行（增量比较输入）。
struct WebDAVLibraryExistingRow: Equatable, Sendable {
    let stableId: String
    let remotePath: String
    let size: Int64?
    /// track.modification_date（微秒 epoch；与 Track 模型注释口径一致）。
    let modificationDateMicros: Int64?
}

/// 增量动作。
enum WebDAVLibraryPlanChange: Equatable, Sendable {
    case insert(WebDAVLibraryRemoteFile)
    case update(WebDAVLibraryRemoteFile, stableId: String)
    case delete(stableId: String, remotePath: String)
}

/// 增量扫描计划（纯函数）：远端 size / lastModified 判新增、变更；远端已消失 → 删除。
///
/// 口径：
/// - 只考虑入库根目录内的远端路径（根外条目忽略）；existing 中根外的行不动（保守）。
/// - 远端存在、库内无 → insert；库内有且 size 或 lastModified 不同 → update；相同 → 不动。
/// - 库内有、远端没有（且行在根内）→ delete（远端已改名 / 删除）。
/// - 某个字段一端缺失（服务端没给 size / mtime）→ 不因此判变更（避免每次全量重写）。
enum WebDAVLibraryIncrementalPlan {
    static func plan(
        remote: [WebDAVLibraryRemoteFile],
        existing: [WebDAVLibraryExistingRow],
        root: String
    ) -> [WebDAVLibraryPlanChange] {
        let normalizedRoot = WebDAVLibraryRoot.normalize(root) ?? ""
        guard !normalizedRoot.isEmpty else { return [] }

        var byPath: [String: WebDAVLibraryRemoteFile] = [:]
        for file in remote where WebDAVLibraryRoot.contains(remotePath: file.remotePath, root: normalizedRoot) {
            byPath[WebDAVCacheLayout.normalize(file.remotePath)] = file
        }
        var existingByPath: [String: WebDAVLibraryExistingRow] = [:]
        for row in existing {
            let path = WebDAVCacheLayout.normalize(row.remotePath)
            guard WebDAVLibraryRoot.contains(remotePath: path, root: normalizedRoot) else { continue }
            existingByPath[path] = row
        }

        var changes: [WebDAVLibraryPlanChange] = []
        for (path, file) in byPath {
            guard let row = existingByPath[path] else {
                changes.append(.insert(file))
                continue
            }
            if isChanged(remote: file, existing: row) {
                changes.append(.update(file, stableId: row.stableId))
            }
        }
        for (path, row) in existingByPath where byPath[path] == nil {
            changes.append(.delete(stableId: row.stableId, remotePath: path))
        }
        return changes.sorted { lhs, rhs in
            lhs.sortKey < rhs.sortKey
        }
    }

    /// size 或 lastModified 是否变化（仅当两端都有值时才比较，缺值不算变化）。
    static func isChanged(remote: WebDAVLibraryRemoteFile, existing: WebDAVLibraryExistingRow) -> Bool {
        if let remoteSize = remote.size, let existingSize = existing.size, remoteSize != existingSize {
            return true
        }
        guard let modified = remote.lastModified else { return false }
        let remoteMicros = Int64((modified.timeIntervalSince1970 * 1_000_000).rounded())
        guard let existingMicros = existing.modificationDateMicros else { return true }
        // 1 秒容差：不同服务器对毫秒截断不一（同一文件不应因此每次重扫都判变更）。
        return abs(remoteMicros - existingMicros) > 1_000_000
    }
}

private extension WebDAVLibraryPlanChange {
    var sortKey: String {
        switch self {
        case .insert(let file): return "0:\(file.remotePath)"
        case .update(let file, _): return "1:\(file.remotePath)"
        case .delete(_, let path): return "2:\(path)"
        }
    }
}
