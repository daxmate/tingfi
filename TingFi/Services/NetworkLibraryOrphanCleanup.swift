//
//  NetworkLibraryOrphanCleanup.swift
//  TingFi
//
//  网络曲库入库行清理唯一入口（2026-12-22）：删除 WebDAV / SMB 服务器，或入库根目录
//  变更 / 清空后，把不再归属的行与引用清掉。
//
//  口径：
//  - 不另写 SQL 删除：复用 removeWebDAVLibraryRows / removeSMBLibraryRows（内部走
//    deleteTrack，连带清 favorite / playlist_item / track_artist / play_history），
//    根外判定复用 WebDAVLibraryRoot.contains / SMBLibraryPlan.contains。
//  - 只删除该服务器（serverID）的网络行；不删缓存文件、不碰本地曲库 / 其他服务器行。
//  - 清理成功后主线程广播 .libraryNeedsRefresh；失败 AppLog 记录，入口 best-effort 继续。
//  - 调用时机：settings 保存成功之后（保存失败不清行）。
//

import Foundation

enum NetworkLibraryOrphanCleanup {
    // MARK: - 删除服务器

    /// WebDAV 服务器配置已删除后：清掉该服务器的全部入库行与引用。
    @discardableResult
    static func webDAVServerDeleted(serverID: String, database: DatabaseManager = .shared) -> Int {
        do {
            let removed = try database.removeWebDAVLibraryRows(serverID: serverID)
            postLibraryNeedsRefresh()
            return removed
        } catch {
            AppLog.error(.db, "❌ [网络曲库] WebDAV 服务器行清理失败 server=\(serverID): \(error)")
            return 0
        }
    }

    /// SMB 服务器配置已删除后：清掉该服务器的全部入库行与引用。
    @discardableResult
    static func smbServerDeleted(serverID: String, database: DatabaseManager = .shared) -> Int {
        do {
            let removed = try database.removeSMBLibraryRows(serverID: serverID)
            postLibraryNeedsRefresh()
            return removed
        } catch {
            AppLog.error(.db, "❌ [网络曲库] SMB 服务器行清理失败 server=\(serverID): \(error)")
            return 0
        }
    }

    // MARK: - 入库根变更

    /// WebDAV 入库根目录变更后：按新 libraryRootPath 清理根外行（空根 = 删全部）。
    @discardableResult
    static func webDAVLibraryRootChanged(
        server: WebDAVServer,
        database: DatabaseManager = .shared
    ) -> Int {
        pruneLibraryRows(
            serverID: server.id.uuidString,
            loadRows: { try database.webDAVLibraryRows(serverID: server.id.uuidString) },
            isInRoot: { WebDAVLibraryRoot.contains(remotePath: $0, root: server.libraryRootPath) },
            database: database,
            label: "WebDAV"
        )
    }

    /// SMB 音乐目录（入库根）变更后：按新 rootPath / share 清理根外行（空根 = 删全部）。
    @discardableResult
    static func smbLibraryRootChanged(
        server: SMBServer,
        database: DatabaseManager = .shared
    ) -> Int {
        pruneLibraryRows(
            serverID: server.id.uuidString,
            loadRows: { try database.smbLibraryRows(serverID: server.id.uuidString) },
            isInRoot: { SMBLibraryPlan.contains(remotePath: $0, server: server) },
            database: database,
            label: "SMB"
        )
    }

    // MARK: - 内部

    private static func pruneLibraryRows(
        serverID: String,
        loadRows: () throws -> [Track],
        isInRoot: (String) -> Bool,
        database: DatabaseManager,
        label: String
    ) -> Int {
        do {
            let rows = try loadRows()
            var removed = 0
            for row in rows {
                let remotePath = row.remotePath ?? row.path
                guard !isInRoot(remotePath) else { continue }
                try database.deleteTrack(byStableId: row.stableId)
                removed += 1
            }
            postLibraryNeedsRefresh()
            return removed
        } catch {
            AppLog.error(.db, "❌ [网络曲库] \(label) 入库根清理失败 server=\(serverID): \(error)")
            return 0
        }
    }

    /// 主线程广播曲库刷新（非主线程调用时切主线程异步发）。
    private static func postLibraryNeedsRefresh() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            }
        }
    }
}
