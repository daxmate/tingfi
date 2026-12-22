//
//  DatabaseManager+SMB.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-4 · SMB 曲目入库的数据库写入口（2026-12-22）。
//
//  口径（镜像 DatabaseManager+WebDAV.swift，核心落库复用 applyRemoteLibraryChanges）：
//  - SMB 行 source = smb、smb_server_id = 服务器 UUID、remote_path/path = 带 share 前缀的规范远端路径。
//  - stableId = smb:<host-port>:<sha256(remotePath)>（SMBIdentity 唯一实现）。
//  - 绝不把 SMB 行的 path 当本地相对路径走 LibraryRoot.absoluteURL(forStoredPath:)。
//  - 删除复用 deleteTrack（连带清 favorite / playlist_item / track_artist / play_history）。
//

import Foundation
import GRDB

typealias SMBLibraryApplyReport = WebDAVLibraryApplyReport

extension DatabaseManager {
    /// 某服务器已入库的全部 SMB 行（按 remote_path 排序）。
    func smbLibraryRows(serverID: String) throws -> [Track] {
        try read { db in
            try Track
                .filter(Column("source") == TrackSource.smb.rawValue
                    && Column("smb_server_id") == serverID)
                .order(Column("remote_path"))
                .fetchAll(db)
        }
    }

    /// 应用 SMB 增量计划（落库核心复用 applyRemoteLibraryChanges）。
    @discardableResult
    func applySMBLibraryChanges(
        serverID: String,
        hostComponent: String,
        changes: [WebDAVLibraryPlanChange]
    ) throws -> SMBLibraryApplyReport {
        try applyRemoteLibraryChanges(
            source: .smb,
            serverID: serverID,
            hostComponent: hostComponent,
            changes: changes
        )
    }

    /// 清掉该服务器的 SMB 入库行与引用（服务器被删 / rootPath 改空时清理入口）；不删远端文件。
    @discardableResult
    func removeSMBLibraryRows(serverID: String) throws -> Int {
        let rows = try smbLibraryRows(serverID: serverID)
        for row in rows {
            try deleteTrack(byStableId: row.stableId)
        }
        return rows.count
    }
}
