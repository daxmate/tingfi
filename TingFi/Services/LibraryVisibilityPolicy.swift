//
//  LibraryVisibilityPolicy.swift
//  TingFi
//
//  主曲库可见性判据的唯一事实源（2026-12-30）。
//
//  主曲库消费面 = 全部歌曲 / 专辑 / 歌手 / 搜索 / 随机播放 / 推荐 / 智能歌单解析。
//  两条独立规则（用户拍板）：
//   1. 服务器曲目（source = webdav / smb，来源判断只走既有 TrackSourceRules.isNetwork）
//      默认不进主曲库；设置开启 `DeleteSettings.includeServerTracksInLibrary` 后才并入。
//   2. 非音乐标记（`Track.isNonMusic`）在 macOS 主曲库隐藏，只在侧栏「非音乐」分区显示；
//      iOS 本期不做非音乐过滤（hidesNonMusic = false）。
//  用户显式收藏 / 自建歌单里的条目保持现状：按显式来源取曲目，不走本判据过滤。
//
//  视图与只读入口只消费本判据，禁止在别处再写一份 source == smb/webdav 或 isNonMusic 判断。
//

import Foundation

/// 主曲库可见性判据（纯逻辑，无 I/O）。
enum LibraryVisibilityPolicy {
    /// 当前平台是否隐藏非音乐曲目（macOS = 是；iOS = 否，本期不做非音乐分区/过滤）。
    static var hidesNonMusic: Bool {
        #if os(macOS)
            return true
        #else
            return false
        #endif
    }

    /// 单曲是否属于主曲库。
    static func isMemberOfMainLibrary(
        _ track: Track,
        includeServerTracks: Bool,
        hidesNonMusic: Bool = LibraryVisibilityPolicy.hidesNonMusic
    ) -> Bool {
        if hidesNonMusic, track.isNonMusic { return false }
        if TrackSourceRules.isNetwork(source: track.source), !includeServerTracks { return false }
        return true
    }

    /// 按设置判定的单曲可见性（设置字段 = `DeleteSettings.includeServerTracksInLibrary`）。
    static func isMemberOfMainLibrary(_ track: Track, settings: DeleteSettings) -> Bool {
        isMemberOfMainLibrary(track, includeServerTracks: settings.includeServerTracksInLibrary)
    }

    /// 过滤出主曲库成员曲目（保持入参顺序）。
    static func filterMainLibrary(
        _ tracks: [Track],
        includeServerTracks: Bool,
        hidesNonMusic: Bool = LibraryVisibilityPolicy.hidesNonMusic
    ) -> [Track] {
        tracks.filter {
            isMemberOfMainLibrary($0, includeServerTracks: includeServerTracks, hidesNonMusic: hidesNonMusic)
        }
    }

    static func filterMainLibrary(_ tracks: [Track], settings: DeleteSettings) -> [Track] {
        filterMainLibrary(tracks, includeServerTracks: settings.includeServerTracksInLibrary)
    }

    /// 主曲库专辑：只保留被主曲库成员曲目引用的专辑（无成员曲目的专辑从主曲库消失）。
    static func filterAlbums(_ albums: [Album], memberTracks: [Track]) -> [Album] {
        let visibleIds = Set(memberTracks.compactMap(\.albumId))
        return albums.filter { album in
            guard let id = album.id else { return false }
            return visibleIds.contains(id)
        }
    }

    /// 主曲库歌手：只保留被主曲库成员曲目引用的歌手（无成员曲目的歌手从主曲库消失）。
    /// `relatedArtistIds` 为 `track_artist` 关联的协作歌手 id（由 DatabaseManager 按成员曲目
    /// stableId 统一查询，union `track.artist_id` + `track_artist`）；纯逻辑判据不直接查库。
    static func filterArtists(
        _ artists: [Artist],
        memberTracks: [Track],
        relatedArtistIds: Set<Int64> = []
    ) -> [Artist] {
        let visibleIds = Set(memberTracks.compactMap(\.artistId)).union(relatedArtistIds)
        return artists.filter { artist in
            guard let id = artist.id else { return false }
            return visibleIds.contains(id)
        }
    }
}
