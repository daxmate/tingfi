//
//  RemoteLibraryDisplayTrack.swift
//  TingFi
//
//  网络曲库浏览页「展示用 Track」构造 + 行文本口径（SMB / WebDAV 共用，2026-12-23）。
//
//  - 未入库 / 未启用入库时按现有规范构造（稳定身份 / 缓存目标 URL / 网络身份），
//    stableId 与浏览器模型 stableID(for:) 完全同口径（磁盘封面缓存可命中）。
//  - 这是只读展示构造，不触发下载 / 入库 / 元数据回填。
//

import Foundation

enum RemoteLibraryDisplayTrack {
    /// SMB 条目 → 展示用 Track（与 SMBBrowserQueue.queueTracks 同口径）。
    static func smbTrack(
        entry: SMBEntry,
        server: SMBServer,
        directory: String,
        baseURL: URL?,
        cacheRoot: URL = WebDAVCacheStore.smbDefaultRootURL()
    ) -> Track? {
        guard let baseURL else { return nil }
        let remote = SMBIdentity.entryRemotePath(share: server.share, directory: directory, name: entry.name)
        let stableID = SMBIdentity.stableID(baseURL: baseURL, remotePath: remote)
        let cacheURL = WebDAVCacheLayout.fileURL(root: cacheRoot, baseURL: baseURL, remotePath: remote)
        return SMBIdentity.makeTrack(
            entry: entry,
            stableID: stableID,
            fileURL: cacheURL,
            server: server,
            remotePath: remote
        )
    }

    /// WebDAV 条目 → 展示用 Track（与 WebDAV 播放队列同口径 + 网络身份字段）。
    static func webDAVTrack(
        entry: WebDAVEntry,
        server: WebDAVServer,
        directory: String,
        baseURL: URL?,
        cacheRoot: URL
    ) -> Track? {
        guard let baseURL else { return nil }
        let remote = WebDAVPath.remotePath(for: entry, basePath: baseURL.path, currentPath: directory)
        let stableID = WebDAVLibraryIdentity.stableID(baseURL: baseURL, remotePath: remote)
        let cacheURL = WebDAVCacheLayout.fileURL(root: cacheRoot, baseURL: baseURL, remotePath: remote)
        var track = WebDAVPlayback.makeTrack(
            displayName: entry.displayName,
            stableID: stableID,
            fileURL: cacheURL,
            fileSize: entry.contentLength
        )
        track.source = TrackSource.webdav.rawValue
        track.webdavServerId = server.id.uuidString
        track.remotePath = remote
        return track
    }
}

/// 网络曲库行文本：已入库行用库内元数据；未入库用文件名去扩展名（唯一规则）。
enum RemoteLibraryDisplayMetadata {
    static func title(for track: Track?, fallbackName: String) -> String {
        if let track, !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return track.displayTitle
        }
        return DisplayScriptNormalizer.display(WebDAVPlayback.title(fromFileName: fallbackName))
    }

    static func artistName(for track: Track?) -> String? {
        guard let track, let name = try? LibraryReads.artistDisplayName(
            forTrackStableId: track.stableId,
            fallbackArtistId: track.artistId
        ), !name.isEmpty else { return nil }
        return name
    }

    static func albumTitle(for track: Track?) -> String? {
        guard let track, let albumId = track.albumId,
              let album = try? LibraryReads.album(id: albumId) else { return nil }
        let title = DisplayScriptNormalizer.display(album.title)
        return title.isEmpty ? nil : title
    }
}
