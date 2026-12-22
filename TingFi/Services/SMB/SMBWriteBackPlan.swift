//
//  SMBWriteBackPlan.swift
//  TingFi
//
//  网络曲库 · SMB 写回纯逻辑（2026-12-22）。
//
//  AMSMB2 4.0.3 语义（读源码核实）：
//  - uploadItem / write(toPath:) 用 SMB2FileHandle(forCreatingIfNotExistsAtPath:)（O_EXCL）→ 目标已存在会失败，
//    所以先写唯一临时文件（同目录隐藏名）再改名。
//  - moveItem(atPath:toPath:) 走 libsmb2 smb2_rename_async，FILE_RENAME_INFORMATION 固定
//    replace_if_exist = 0 → 目标已存在时返回冲突（不能原子覆盖）。
//  - 结论（与 WebDAV 同口径）：不改名时允许降级为整文件覆盖（truncate + 写目标）；
//    改名时目标不存在走 moveItem 成功；改名 + MOVE 不支持 / 目标已存在 → 失败，绝不退回直接覆盖
//    （否则服务器留下新旧两份或覆盖掉另一首同名的歌）。
//
//  本文件只放错误分类 / 结果判定（无网络、无 IO），便于单测。
//

import Foundation

/// SMB 写回分类错误（取消统一透传 CancellationError / 归一到 CancellationError）。
enum SMBWriteError: Error, Equatable, Sendable, LocalizedError {
    /// share 前缀口径不匹配 / 路径为空。
    case invalidPath
    /// 改名后的目标在服务器上已存在（不覆盖别首同名文件）。
    case targetExists
    /// 改名需要 MOVE，但服务器不支持。
    case renameNotSupported

    var messageKey: String {
        switch self {
        case .invalidPath: return "smb_write_error_invalid_path"
        case .targetExists: return "smb_scrape_error_target_exists"
        case .renameNotSupported: return "smb_scrape_error_rename_not_supported"
        }
    }

    var errorDescription: String? {
        messageKey.localized
    }
}

enum SMBWriteBackPlan {
    enum MoveOutcome: Equatable, Sendable {
        case done
        /// MOVE 不可用，但仅在不改名的前提下允许整文件覆盖降级。
        case fallbackDirectOverwrite
        case fail(reason: String)
    }

    /// 临时远端路径（带 share 前缀）：同目录 + 隐藏文件名 + 唯一后缀（复用 WebDAV 命名规则）。
    static func temporaryPath(for remotePath: String, token: String) -> String {
        WebDAVWriteBackPlan.temporaryPath(for: remotePath, token: token)
    }

    /// 目标远端路径（带 share 前缀）：不改名 = 原路径；改名 = 同目录新文件名（只取末段）。
    static func targetPath(originalRemotePath: String, renamedFileName: String?) -> String {
        WebDAVWriteBackPlan.targetPath(
            originalRemotePath: originalRemotePath,
            renamedFileName: renamedFileName
        )
    }

    static func allowsDirectOverwriteFallback(originalRemotePath: String, targetPath: String) -> Bool {
        targetPath == originalRemotePath
    }

    /// MOVE 结果 → 处置（nil = 成功）。
    static func moveOutcome(forMoveError error: (any Error)?) -> MoveOutcome {
        guard let error else { return .done }
        if error is CancellationError { return .fail(reason: "cancelled") }
        guard let smbError = error as? SMBError else {
            return .fail(reason: "move_failed")
        }
        switch smbError {
        case .cancelled:
            return .fail(reason: "cancelled")
        case .notSupported:
            // SMB MOVE 不被服务器支持（含 libsmb2 rename 固定 replace_if_exist=0 语义下的不可替换）
            return .fallbackDirectOverwrite
        case .nameCollision:
            // 目标已存在：不改名可整文件覆盖；改名视为目标冲突（由调用方按 renamed 判）
            return .fallbackDirectOverwrite
        case .notFound:
            return .fail(reason: "not_found")
        case .accessDenied:
            return .fail(reason: "access_denied")
        case .authenticationFailed:
            return .fail(reason: "authentication_failed")
        case .connectionFailed, .notConnected:
            return .fail(reason: "connection_failed")
        case .timeout:
            return .fail(reason: "timeout")
        case .invalidAddress, .invalidArgument, .missingShare, .shareNotFound,
             .ioFailure, .unknown:
            return .fail(reason: "move_failed")
        }
    }
}
