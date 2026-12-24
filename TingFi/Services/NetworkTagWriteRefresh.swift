//
//  NetworkTagWriteRefresh.swift
//  TingFi
//
//  网络曲库（WebDAV / SMB）标签写回成功后的唯一刷新入口（2026-12-24）。
//
//  写回后必须完成的四件事全部收敛在此，禁止写回消费点各自拼装：
//  ① 按最终 stableId 取行与缓存文件 → refreshMetadataAndReturnPlayableTrack(fileChanged: true) 全量回填 DB；
//  ② ArtworkManager.forceRefreshArtwork(for:)（清内存/缩略图/磁盘映射 + 远端 negative cache + 发 artworkRefreshed）；
//  ③ 旧 stableId 也清一次 RemoteEmbeddedArtworkService negative cache（改名 / 旧缓存场景）；
//  ④ post 一次 .libraryNeedsRefresh。
//

import Foundation

enum NetworkTagWriteRefresh {
    /// 标签写回成功后的唯一刷新入口（WebDAV / SMB 共用）。
    /// - Parameters:
    ///   - oldStableId: 写回前的行 stableId（改名场景与 newStableId 不同）。
    ///   - newStableId: 写回 / 改名迁移后的行 stableId。
    ///   - finalRemotePath: 写回后的最终远端路径（缓存键口径）。
    ///   - baseURL: 来源 baseURL（缓存查找口径）。
    ///   - cache: 进程共享 WebDAVCacheStore。
    /// - Returns: 刷新后的 Track（行或缓存文件不存在时为 nil）。
    @discardableResult
    static func refreshAfterWriteBack(
        oldStableId: String,
        newStableId: String,
        finalRemotePath: String,
        baseURL: URL,
        cache: WebDAVCacheStore,
        database: DatabaseManager = .shared
    ) async -> Track? {
        var refreshed: Track?
        if let row = try? database.getTrack(byStableId: newStableId),
           let cached = await cache.cachedURL(baseURL: baseURL, remotePath: finalRemotePath) {
            let track = await WebDAVTrackLocator.refreshMetadataAndReturnPlayableTrack(
                row,
                localURL: cached,
                fileChanged: true,
                database: database
            )
            _ = await ArtworkManager.shared.forceRefreshArtwork(for: track)
            refreshed = track
        }
        await RemoteEmbeddedArtworkService.shared.invalidate(stableId: oldStableId)
        await postLibraryRefresh()
        return refreshed
    }

    /// 网络曲库列表刷新通知的唯一出口（写回刷新与入库扫描刷新共用同一信号）。
    @MainActor
    static func postLibraryRefresh() {
        NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
    }
}
