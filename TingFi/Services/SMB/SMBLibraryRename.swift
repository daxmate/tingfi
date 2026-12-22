//
//  SMBLibraryRename.swift
//  TingFi
//
//  网络曲库 · SMB 改名后的库行迁移唯一入口（2026-12-22）。
//  复用既有 DatabaseManager.migrateTrackStableIdAndPath（DB 引用表 + 文件侧引用唯一入口），
//  再把 remote_path / path 更新为新远端路径；失败 / 回滚路径不调用。
//

import Foundation

enum SMBLibraryRename {
    /// - Returns: 新 stableId；旧行不存在 → nil（无操作）。
    @discardableResult
    static func applySuccessfulRename(
        baseURL: URL,
        oldRemotePath: String,
        newRemotePath: String,
        database: DatabaseManager = .shared
    ) throws -> String? {
        let mapping = SMBIdentity.renameRemapping(
            baseURL: baseURL,
            oldRemotePath: oldRemotePath,
            newRemotePath: newRemotePath
        )
        guard let mapping else {
            return SMBIdentity.stableID(baseURL: baseURL, remotePath: newRemotePath)
        }
        let normalizedNew = WebDAVCacheLayout.normalize(newRemotePath)
        guard try database.getTrack(byStableId: mapping.old) != nil else { return nil }
        try database.migrateTrackStableIdAndPath(
            oldStableId: mapping.old,
            newStableId: mapping.new,
            newPath: normalizedNew
        )
        try database.updateRemotePath(stableId: mapping.new, remotePath: normalizedNew)
        AppLog.info(.db, "🔁 [SMB 入库] 改名迁移 \(mapping.old) -> \(mapping.new)")
        return mapping.new
    }
}
