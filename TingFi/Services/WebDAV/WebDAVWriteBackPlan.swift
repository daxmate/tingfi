//
//  WebDAVWriteBackPlan.swift
//  TingFi
//
//  网络曲库 · 刮削写回纯逻辑（2026-12-22）。
//
//  写回协议（用户拍板）：PUT 到同目录临时文件 → MOVE 原子替换目标；
//  MOVE 不支持（405/501）且不改名 → 降级直接 PUT 覆盖目标；改名时 MOVE 不支持 = 失败
//  （不能直接 PUT，否则服务器留下新旧两份）。临时文件清理 best-effort DELETE。
//  本文件只放路径规则与 MOVE 结果判定（无网络、无 IO），便于单测锚住每条可变红。
//

import Foundation

enum WebDAVWriteBackPlan {
    /// MOVE 结果判定：成功继续 / 降级直接 PUT / 失败。
    enum MoveOutcome: Equatable, Sendable {
        case done
        case fallbackDirectPut
        case fail(reason: String)
    }

    /// 临时路径：同目录 + 隐藏文件名 + 唯一后缀（防并发冲突）；保留扩展名。
    static func temporaryPath(for remotePath: String, token: String) -> String {
        let parts = split(remotePath)
        let nsName = parts.fileName as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? parts.fileName : String(parts.fileName.dropLast(ext.count + 1))
        let safeToken = token.replacingOccurrences(of: "/", with: "_")
        let tempName = ext.isEmpty
            ? ".\(stem).tingfi-tmp-\(safeToken)"
            : ".\(stem).tingfi-tmp-\(safeToken).\(ext)"
        return join(directory: parts.directory, name: tempName)
    }

    /// 目标路径：不改名 = 原 remotePath；改名 = 同目录 + 新文件名（只取末段，禁止跳出同目录）。
    static func targetPath(originalRemotePath: String, renamedFileName: String?) -> String {
        guard let renamedFileName else { return originalRemotePath }
        let trimmed = renamedFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return originalRemotePath }
        let name = (trimmed as NSString).lastPathComponent
        guard !name.isEmpty else { return originalRemotePath }
        let parts = split(originalRemotePath)
        return join(directory: parts.directory, name: name)
    }

    /// 降级直接 PUT 的唯一判据：目标路径与原路径相同（不改名）。
    /// 改名后直接 PUT 目标不会删除旧文件 → 服务器留下新旧两份，禁止降级。
    static func allowsDirectPutFallback(originalRemotePath: String, targetPath: String) -> Bool {
        targetPath == originalRemotePath
    }

    /// MOVE 结果 → 处置（nil = 成功）。
    /// 405/501（`.notSupported`）→ fallbackDirectPut（调用方再按是否改名决定能否走）；
    /// 412/409（`.conflict`）→ 失败（不静默覆盖）。
    static func moveOutcome(forMoveError error: (any Error)?) -> MoveOutcome {
        guard let error else { return .done }
        if error is CancellationError { return .fail(reason: "cancelled") }
        guard let writeError = error as? WebDAVWriteError else {
            return .fail(reason: "move_failed")
        }
        switch writeError {
        case .notSupported:
            return .fallbackDirectPut
        case .renameNotSupported:
            return .fail(reason: "rename_not_supported")
        case .conflict:
            return .fail(reason: "target_exists")
        case .unauthorized:
            return .fail(reason: "unauthorized")
        case .forbidden:
            return .fail(reason: "forbidden")
        case .notFound:
            return .fail(reason: "not_found")
        case .insufficientStorage:
            return .fail(reason: "insufficient_storage")
        case .serverError(let status):
            return .fail(reason: "server_error_\(status)")
        case .timeout:
            return .fail(reason: "timeout")
        case .network:
            return .fail(reason: "network")
        case .cancelled:
            return .fail(reason: "cancelled")
        }
    }

    // MARK: - 内部

    private static func split(_ path: String) -> (directory: String, fileName: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        let directory = String(path[..<slash])
        let name = String(path[path.index(after: slash)...])
        return (directory, name)
    }

    private static func join(directory: String, name: String) -> String {
        directory.isEmpty ? name : "\(directory)/\(name)"
    }
}
