//
//  DatabaseManager+WebDAV.swift
//  TingFi
//
//  WebDAV 曲目入库（2026-12-22）的数据库写入口：增量计划落库 / 远端改名迁移 /
//  播放下载后的元数据回填。行形状与本地曲目一致（同一 track 表），仅多 source /
//  webdav_server_id / remote_path 三列；favorite / playlist_item / track_artist /
//  play_history 等 stable_id 关系表照常可用（stableId 即 webdav:<host>:<hash>）。
//
//  存储口径：WebDAV 行的 track.path = 规范远端路径（remotePath，同一值也写入
//  remote_path 列）；**不是**本地曲库相对路径 —— 本地文件解析一律走
//  WebDAVTrackLocator / LibraryRoot 的本地分支，绝不对 WebDAV 行调用
//  LibraryRoot.absoluteURL(forStoredPath:)。
//

import Foundation
import GRDB

struct WebDAVLibraryApplyReport: Equatable, Sendable {
    var inserted = 0
    var updated = 0
    var deleted = 0
}

extension DatabaseManager {
    // MARK: - 查询

    /// 某服务器已入库的全部 WebDAV 行（按 remote_path 索引的增量输入）。
    func webDAVLibraryRows(serverID: String) throws -> [Track] {
        try read { db in
            try Track
                .filter(Column("source") == TrackSource.webdav.rawValue
                    && Column("webdav_server_id") == serverID)
                .order(Column("remote_path"))
                .fetchAll(db)
        }
    }

    // MARK: - 落库（增量计划）

    /// 应用增量计划：insert / update 在一个写事务内；delete 复用既有 deleteTrack 口径
    /// （连带清 favorite / playlist_item / track_artist / play_history —— 与本地删曲一致；
    /// 远端文件消失时曲目引用一并清理，用户收藏不会留下悬空 stableId 行）。
    @discardableResult
    func applyWebDAVLibraryChanges(
        serverID: String,
        hostComponent: String,
        changes: [WebDAVLibraryPlanChange]
    ) throws -> WebDAVLibraryApplyReport {
        try applyRemoteLibraryChanges(
            source: .webdav,
            serverID: serverID,
            hostComponent: hostComponent,
            changes: changes
        )
    }

    /// 远端曲目入库落库唯一核心（WebDAV / SMB 共用）：insert / update 在一个写事务内；
    /// delete 复用既有 deleteTrack 口径（连带清引用表）。
    @discardableResult
    func applyRemoteLibraryChanges(
        source: TrackSource,
        serverID: String,
        hostComponent: String,
        changes: [WebDAVLibraryPlanChange]
    ) throws -> WebDAVLibraryApplyReport {
        var report = WebDAVLibraryApplyReport()
        var deletes: [(stableId: String, remotePath: String)] = []
        let modifications = changes.filter {
            if case .delete = $0 { return false }
            return true
        }
        if !modifications.isEmpty {
            try write { db in
                for change in modifications {
                    switch change {
                    case .insert(let file):
                        let path = WebDAVCacheLayout.normalize(file.remotePath)
                        let stableId = Self.remoteLibraryStableID(
                            source: source,
                            hostComponent: hostComponent,
                            remotePath: path
                        )
                        if var existing = try Track.filter(Column("stable_id") == stableId).fetchOne(db) {
                            Self.applyRemoteFile(file, path: path, to: &existing)
                            Self.applyRemoteSource(source: source, serverID: serverID, to: &existing)
                            existing.remotePath = path
                            existing.path = path
                            try existing.update(db)
                            report.updated += 1
                        } else {
                            let track = Self.normalizedTitleTrack(Self.makeRemoteLibraryTrack(
                                source: source,
                                stableId: stableId,
                                serverID: serverID,
                                file: file,
                                path: path
                            ))
                            try track.insert(db)
                            report.inserted += 1
                        }
                    case .update(let file, let stableId):
                        guard var existing = try Track.filter(Column("stable_id") == stableId).fetchOne(db) else {
                            continue
                        }
                        let path = WebDAVCacheLayout.normalize(file.remotePath)
                        Self.applyRemoteFile(file, path: path, to: &existing)
                        Self.applyRemoteSource(source: source, serverID: serverID, to: &existing)
                        existing.remotePath = path
                        existing.path = path
                        try existing.update(db)
                        report.updated += 1
                    case .delete:
                        break
                    }
                }
            }
        }
        for change in changes {
            if case .delete(let stableId, let remotePath) = change {
                deletes.append((stableId, remotePath))
            }
        }
        for item in deletes {
            guard try getTrack(byStableId: item.stableId) != nil else { continue }
            try deleteTrack(byStableId: item.stableId)
            report.deleted += 1
        }
        return report
    }

    /// 该服务器的入库行全部清掉（取消入库 / 删除服务器时调用；只删 DB 行与引用，不删远端文件）。
    @discardableResult
    func removeWebDAVLibraryRows(serverID: String) throws -> Int {
        let rows = try webDAVLibraryRows(serverID: serverID)
        for row in rows {
            try deleteTrack(byStableId: row.stableId)
        }
        return rows.count
    }

    // MARK: - 元数据回填

    /// 播放 / 下载 / 刮削拿到本地文件后回填 WebDAV 行元数据。
    /// 规则：只补空字段；title 仅当仍是「文件名派生标题」（未被刮削结果覆盖）或文件变更时更新；
    /// durationMs 为空或文件变更时更新。返回更新后的行（供调用方构造可播放 Track）。
    @discardableResult
    func backfillWebDAVTrackMetadata(
        stableId: String,
        metadata: AudioMetadata,
        fileChanged: Bool
    ) throws -> Track? {
        try backfillNetworkTrackMetadata(
            stableId: stableId,
            metadata: metadata,
            fileChanged: fileChanged
        )
    }

    /// 播放 / 下载 / 刮削拿到本地文件后回填网络曲目行（WebDAV + SMB）元数据。
    /// 规则：只补空字段；title 仅当仍是「文件名派生标题」（未被刮削结果覆盖）或文件变更时更新；
    /// durationMs 为空或文件变更时更新。返回更新后的行（供调用方构造可播放 Track）。
    @discardableResult
    func backfillNetworkTrackMetadata(
        stableId: String,
        metadata: AudioMetadata,
        fileChanged: Bool
    ) throws -> Track? {
        guard var track = try getTrack(byStableId: stableId),
              TrackSourceRules.isNetwork(source: track.source) else {
            return nil
        }
        let derivedTitle = WebDAVPlayback.title(fromFileName: track.remotePath ?? track.path)
        if let parsedTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !parsedTitle.isEmpty,
           fileChanged || track.title == derivedTitle {
            track.title = DisplayScriptNormalizer.canonical(parsedTitle)
        }
        if track.durationMs == nil || fileChanged {
            if let duration = metadata.durationMs { track.durationMs = duration }
        }
        if track.sampleRate == nil { track.sampleRate = metadata.sampleRate }
        if track.bitDepth == nil { track.bitDepth = metadata.bitDepth }
        if track.channels == nil { track.channels = metadata.channels }
        if track.genre == nil { track.genre = AudioMetadataParser.normalizedGenre(metadata.genre) }
        if track.trackNo == nil { track.trackNo = metadata.trackNumber }
        if track.discNo == nil { track.discNo = metadata.discNumber }
        if track.hasEmbeddedArt == false { track.hasEmbeddedArt = metadata.hasEmbeddedArt }

        if track.artistId == nil,
           let artistName = metadata.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
           !artistName.isEmpty {
            let artist = try upsertArtist(name: artistName)
            track.artistId = artist.id
        }
        if track.albumId == nil,
           let albumTitle = metadata.album?.trimmingCharacters(in: .whitespacesAndNewlines),
           !albumTitle.isEmpty {
            let album = try upsertAlbum(
                title: albumTitle,
                artistId: track.artistId,
                year: metadata.year,
                albumArtist: metadata.albumArtist
            )
            track.albumId = album.id
        }
        try write { db in
            try track.update(db)
        }
        return track
    }

    /// 远端改名后更新 remote_path（stableId/path 已由 migrateTrackStableIdAndPath 迁移）。
    func updateWebDAVRemotePath(stableId: String, remotePath: String) throws {
        try updateRemotePath(stableId: stableId, remotePath: remotePath)
    }

    /// 网络曲库行（WebDAV / SMB）远端路径更新唯一实现（改名迁移后由两个来源共用）。
    func updateRemotePath(stableId: String, remotePath: String) throws {
        let normalized = WebDAVCacheLayout.normalize(remotePath)
        try write { db in
            guard var track = try Track.filter(Column("stable_id") == stableId).fetchOne(db) else { return }
            track.remotePath = normalized
            track.path = normalized
            try track.update(db)
        }
    }

    // MARK: - 内部

    /// 远端稳定身份唯一分派（webdav → WebDAVLibraryIdentity；smb → SMBIdentity）。
    static func remoteLibraryStableID(
        source: TrackSource,
        hostComponent: String,
        remotePath: String
    ) -> String {
        switch source {
        case .smb:
            return SMBIdentity.stableID(hostComponent: hostComponent, remotePath: remotePath)
        case .local, .webdav:
            return WebDAVLibraryIdentity.stableID(hostComponent: hostComponent, remotePath: remotePath)
        }
    }

    static func makeRemoteLibraryTrack(
        source: TrackSource,
        stableId: String,
        serverID: String,
        file: WebDAVLibraryRemoteFile,
        path: String
    ) -> Track {
        var track = Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: WebDAVPlayback.title(fromFileName: path),
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: file.size,
            modificationDate: micros(from: file.lastModified),
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false,
            replaygainSource: nil,
            replaygainAnalysisState: nil,
            replaygainAnalyzedAt: nil,
            replaygainAlbumAnalysisAt: nil,
            isOffline: nil,
            cueSourcePath: nil,
            cueTrackNo: nil,
            startOffset: nil,
            endOffset: nil
        )
        track.source = source == .smb ? TrackSource.smb.rawValue : TrackSource.webdav.rawValue
        if source == .smb {
            track.smbServerId = serverID
        } else {
            track.webdavServerId = serverID
        }
        track.remotePath = path
        return track
    }

    private static func applyRemoteSource(source: TrackSource, serverID: String, to track: inout Track) {
        if source == .smb {
            track.source = TrackSource.smb.rawValue
            track.smbServerId = serverID
            track.webdavServerId = nil
        } else {
            track.source = TrackSource.webdav.rawValue
            track.webdavServerId = serverID
            track.smbServerId = nil
        }
    }

    private static func normalizedTitleTrack(_ track: Track) -> Track {
        var copy = track
        copy.title = DisplayScriptNormalizer.canonical(copy.title)
        return copy
    }

    private static func applyRemoteFile(
        _ file: WebDAVLibraryRemoteFile,
        path: String,
        to existing: inout Track
    ) {
        existing.fileSize = file.size
        existing.modificationDate = micros(from: file.lastModified)
        if existing.title.isEmpty {
            existing.title = WebDAVPlayback.title(fromFileName: path)
        }
    }

    private static func micros(from date: Date?) -> Int64? {
        date.map { Int64(($0.timeIntervalSince1970 * 1_000_000).rounded()) }
    }
}
