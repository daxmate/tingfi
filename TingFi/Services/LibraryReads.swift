//
//  LibraryReads.swift
//  TingFi
//
//  视图层「只读查询」的唯一入口（2026-09-17 P0 收口）。
//
//  背景：审计 2026-08-29 / 2026-09-12 两轮都点名「视图直连 DatabaseManager」，
//  但两轮报告都没变成可执行机制 → 本次把它变成硬约束：
//    - `TingFi/Views/**` 与声明了 SwiftUI View 的 `TingFi/Mac/**` 文件里，
//      不得再出现 `DatabaseManager`；
//    - 查询走本文件，曲目/播放列表**变更**走 `TrackDeletionService` / `PlaylistMutations`；
//    - 由 `ViewDataAccessContractTests` 在 CI 里守（存量清单只能减不能增，见该文件）。
//
//  为什么不是「再加一层 ViewModel」：本仓库的现状是 View 直接持服务单例，
//  真正缺的不是又一层类型，而是**一个不许绕过的入口**（同 `AppNotifications` /
//  `PlaybackOrderIcon` 的收口写法）。所以这里是纯转发 enum，无生命周期、无 DI 负担。
//
//  行为：**纯转发**，不改变任何查询语义（含各 limit 默认值、cache 行为）。
//

import Foundation
import GRDB

/// 曲库只读查询唯一入口。全部 `throws` 与 `DatabaseManager` 同义，视图自己决定怎么兜错。
enum LibraryReads {
    // MARK: - 曲目

    static func track(stableId: String) throws -> Track? {
        try DatabaseManager.shared.getTrack(byStableId: stableId)
    }

    /// 按文件路径取曲目（改名/迁移后用新路径回查）。
    static func track(path: String) throws -> Track? {
        try DatabaseManager.shared.getTrack(byPath: path)
    }

    /// 全量曲目（含服务器曲目与非音乐曲目）：同步 / 备份 / 导出 / 迁移 / 重复检测等需要
    /// 完整行集的调用方使用。**主曲库展示一律走 `mainLibraryTracks()`**。
    static func allTracks() throws -> [Track] {
        try DatabaseManager.shared.getAllTracks()
    }

    /// 主曲库成员曲目（全部歌曲 / 专辑 / 歌手 / 搜索 / 随机播放 / 推荐 / 智能歌单）。
    /// 可见性判据唯一入口 = `LibraryVisibilityPolicy`（服务器曲目开关 + 非音乐标记）。
    static func mainLibraryTracks() throws -> [Track] {
        let all = try DatabaseManager.shared.getAllTracks()
        return LibraryVisibilityPolicy.filterMainLibrary(all, settings: DeleteSettings.load())
    }

    static func tracksMissingYearOrGenre() throws -> [Track] {
        try DatabaseManager.shared.getTracksMissingYearOrGenre()
    }

    /// 按 stableId 取曲目，**保持入参顺序**（列表顺序敏感的调用方用这个）。
    static func tracksPreservingOrder(stableIds: [String]) throws -> [Track] {
        try DatabaseManager.shared.getTracksByStableIdsPreservingOrder(stableIds)
    }

    static func tracks(artistId: Int64) throws -> [Track] {
        let tracks = try DatabaseManager.shared.getTracksByArtistId(artistId)
        return LibraryVisibilityPolicy.filterMainLibrary(tracks, settings: DeleteSettings.load())
    }

    static func tracks(albumId: Int64) throws -> [Track] {
        let tracks = try DatabaseManager.shared.getTracksByAlbumId(albumId)
        return LibraryVisibilityPolicy.filterMainLibrary(tracks, settings: DeleteSettings.load())
    }

    static func isFavorite(trackStableId: String) throws -> Bool {
        try DatabaseManager.shared.isFavorite(trackStableId: trackStableId)
    }

    /// 全量收藏曲目 id（一次查询）。展示端唯一事实源 `FavoritesStore` 的快照来源；
    /// 视图层纪律不变：不得逐条查库，也不得绕过 FavoritesStore 自持收藏状态。
    static func favoriteIds() throws -> Set<String> {
        Set(try DatabaseManager.shared.getFavorites())
    }

    // MARK: - 艺人

    static func artist(id: Int64) throws -> Artist? {
        try DatabaseManager.shared.read { db in
            try Artist.fetchOne(db, key: id)
        }
    }

    static func artists(ids: [Int64]) throws -> [Artist] {
        guard !ids.isEmpty else { return [] }
        return try DatabaseManager.shared.read { db in
            try Artist.filter(ids.contains(Column("id"))).fetchAll(db)
        }
    }

    static func artistNamesById() throws -> [Int64: String] {
        try DatabaseManager.shared.getAllArtistNamesById()
    }

    static func artistDisplayName(forTrackStableId stableId: String, fallbackArtistId: Int64?) throws -> String? {
        try DatabaseManager.shared.getArtistDisplayName(
            forTrackStableId: stableId,
            fallbackArtistId: fallbackArtistId
        )
    }

    static func artistDisplayNames(
        forTrackStableIds stableIds: [String],
        fallbackArtistIdsByStableId: [String: Int64] = [:]
    ) throws -> [String: String] {
        try DatabaseManager.shared.getArtistDisplayNames(
            forTrackStableIds: stableIds,
            fallbackArtistIdsByStableId: fallbackArtistIdsByStableId
        )
    }

    // MARK: - 专辑

    static func album(id: Int64) throws -> Album? {
        try DatabaseManager.shared.read { db in
            try Album.fetchOne(db, key: id)
        }
    }

    static func albums(artistId: Int64) throws -> [Album] {
        let albums = try DatabaseManager.shared.getAlbumsByArtistId(artistId)
        guard !albums.isEmpty else { return [] }
        let visibleAlbumIds = Set(try tracks(artistId: artistId).compactMap(\.albumId))
        return albums.filter { album in
            guard let id = album.id else { return false }
            return visibleAlbumIds.contains(id)
        }
    }

    /// 排序上下文：按 id 批量取专辑名 + 年份（一次查询，禁止逐条查库）。
    static func albumSortMetadata(albumIds: [Int64]) throws -> (names: [Int64: String], years: [Int64: Int]) {
        guard !albumIds.isEmpty else { return ([:], [:]) }
        let albums = try DatabaseManager.shared.read { db in
            try Album.filter(albumIds.contains(Column("id"))).fetchAll(db)
        }
        var names: [Int64: String] = [:]
        var years: [Int64: Int] = [:]
        for album in albums {
            guard let id = album.id else { continue }
            names[id] = album.title
            if let year = album.year { years[id] = year }
        }
        return (names, years)
    }

    /// 专辑 id → 标题（重复检测等需要「按 id 批量显示专辑名」的场景）。
    static func albumTitlesById() throws -> [Int64: String] {
        try DatabaseManager.shared.getAllAlbums().reduce(into: [Int64: String]()) { result, album in
            guard let id = album.id else { return }
            result[id] = album.title
        }
    }

    // MARK: - 播放列表

    static func playlists() throws -> [Playlist] {
        try DatabaseManager.shared.getAllPlaylists()
    }

    static func playlistItems(playlistId: Int64) throws -> [PlaylistItem] {
        try DatabaseManager.shared.getPlaylistItems(playlistId: playlistId)
    }

    /// 该曲目出现在哪些播放列表里（「加入播放列表」多选面板的勾选态）。
    static func playlistIdsContaining(trackStableId: String) throws -> [Int64] {
        try DatabaseManager.shared.read { db in
            try PlaylistItem
                .filter(Column("track_stable_id") == trackStableId)
                .fetchAll(db)
                .map(\.playlistId)
        }
    }

    // MARK: - 搜索

    /// 三条搜索统一口径：先取全部匹配 → 按主曲库可见性过滤 → 最后截断 limit，
    /// 保证 limit 是「可见结果」的条数上限（隐藏项不再占满 limit 导致结果变少/为空）。
    static func searchTracks(query: String, limit: Int = 50) throws -> [Track] {
        let tracks = try DatabaseManager.shared.searchTracks(query: query)
        let visible = LibraryVisibilityPolicy.filterMainLibrary(tracks, settings: DeleteSettings.load())
        return Array(visible.prefix(limit))
    }

    static func searchArtists(query: String, limit: Int = 20) throws -> [Artist] {
        let artists = try DatabaseManager.shared.searchArtists(query: query)
        guard !artists.isEmpty else { return [] }
        let memberTracks = try mainLibraryTracks()
        let relatedArtistIds = try DatabaseManager.shared.getArtistIds(
            forTrackStableIds: memberTracks.map(\.stableId)
        )
        let visible = LibraryVisibilityPolicy.filterArtists(
            artists,
            memberTracks: memberTracks,
            relatedArtistIds: relatedArtistIds
        )
        return Array(visible.prefix(limit))
    }

    static func searchAlbums(query: String, limit: Int = 30) throws -> [Album] {
        let albums = try DatabaseManager.shared.searchAlbums(query: query)
        guard !albums.isEmpty else { return [] }
        let visible = LibraryVisibilityPolicy.filterAlbums(albums, memberTracks: try mainLibraryTracks())
        return Array(visible.prefix(limit))
    }

    static func searchPlaylists(query: String, limit: Int = 15) throws -> [Playlist] {
        try DatabaseManager.shared.searchPlaylists(query: query, limit: limit)
    }
}
