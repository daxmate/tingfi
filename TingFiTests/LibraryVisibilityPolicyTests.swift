//
//  LibraryVisibilityPolicyTests.swift
//  TingFiTests
//
//  主曲库可见性（服务器曲目入曲库开关 + 非音乐判据）+ 形状契约（2026-12-30）。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

private func makeTrack(
    stableId: String,
    source: String = TrackSource.local.rawValue,
    isNonMusic: Bool = false
) -> Track {
    var track = Track(stableId: stableId, title: stableId, path: "Music/\(stableId).mp3")
    track.source = source
    track.isNonMusic = isNonMusic
    return track
}

@Suite("主曲库可见性判据（LibraryVisibilityPolicy）")
struct LibraryVisibilityPolicyTests {
    @Test("本地曲目默认属于主曲库")
    func localTrackIsMember() {
        #expect(LibraryVisibilityPolicy.isMemberOfMainLibrary(makeTrack(stableId: "a"), includeServerTracks: false))
    }

    @Test("服务器曲目默认不进主曲库；打开开关后并入（WebDAV / SMB 同一判据）")
    func serverTracksFollowSetting() {
        let webdav = makeTrack(stableId: "w", source: TrackSource.webdav.rawValue)
        let smb = makeTrack(stableId: "s", source: TrackSource.smb.rawValue)
        #expect(!LibraryVisibilityPolicy.isMemberOfMainLibrary(webdav, includeServerTracks: false))
        #expect(!LibraryVisibilityPolicy.isMemberOfMainLibrary(smb, includeServerTracks: false))
        #expect(LibraryVisibilityPolicy.isMemberOfMainLibrary(webdav, includeServerTracks: true))
        #expect(LibraryVisibilityPolicy.isMemberOfMainLibrary(smb, includeServerTracks: true))
    }

    @Test("非音乐标记：hidesNonMusic 为真时隐藏，为假时保留")
    func nonMusicHidesOnlyWhenPlatformHides() {
        let nonMusic = makeTrack(stableId: "n", isNonMusic: true)
        #expect(!LibraryVisibilityPolicy.isMemberOfMainLibrary(nonMusic, includeServerTracks: true, hidesNonMusic: true))
        #expect(LibraryVisibilityPolicy.isMemberOfMainLibrary(nonMusic, includeServerTracks: true, hidesNonMusic: false))
    }

    @Test("服务器 + 非音乐叠加：任一规则命中即隐藏")
    func combinedRules() {
        let track = makeTrack(stableId: "sn", source: TrackSource.smb.rawValue, isNonMusic: true)
        #expect(!LibraryVisibilityPolicy.isMemberOfMainLibrary(track, includeServerTracks: false, hidesNonMusic: false))
        #expect(!LibraryVisibilityPolicy.isMemberOfMainLibrary(track, includeServerTracks: true, hidesNonMusic: true))
        #expect(LibraryVisibilityPolicy.isMemberOfMainLibrary(track, includeServerTracks: true, hidesNonMusic: false))
    }

    @Test("filterMainLibrary 保持顺序并同时应用两条规则")
    func filterKeepsOrder() {
        let tracks = [
            makeTrack(stableId: "local"),
            makeTrack(stableId: "server", source: TrackSource.webdav.rawValue),
            makeTrack(stableId: "nonMusic", isNonMusic: true),
            makeTrack(stableId: "local2"),
        ]
        let filtered = LibraryVisibilityPolicy.filterMainLibrary(tracks, includeServerTracks: false, hidesNonMusic: true)
        #expect(filtered.map(\.stableId) == ["local", "local2"])
    }

    @Test("专辑 / 歌手只保留有主曲库成员曲目的")
    func albumsAndArtistsFilteredByMembers() throws {
        var t1 = makeTrack(stableId: "a")
        t1.albumId = 1
        t1.artistId = 10
        var t2 = makeTrack(stableId: "b")
        t2.albumId = 2
        t2.artistId = 20
        let albums = [Album(id: 1, artistId: 10, title: "A", year: nil, albumArtist: nil),
                      Album(id: 2, artistId: 20, title: "B", year: nil, albumArtist: nil)]
        let artists = [Artist(id: 10, name: "X"), Artist(id: 20, name: "Y")]
        let memberTracks = [t1]
        #expect(LibraryVisibilityPolicy.filterAlbums(albums, memberTracks: memberTracks).compactMap(\.id) == [1])
        #expect(LibraryVisibilityPolicy.filterArtists(artists, memberTracks: memberTracks).compactMap(\.id) == [10])
        #expect(LibraryVisibilityPolicy.filterAlbums(albums, memberTracks: [t1, t2]).count == 2)
    }

    @Test("filterArtists 合并 track_artist 协作歌手 id")
    func artistFilterUsesRelatedArtistIds() {
        let member = makeTrack(stableId: "member")
        let artists = [
            Artist(id: 10, name: "X"),
            Artist(id: 20, name: "Y"),
            Artist(id: 30, name: "Z"),
        ]
        let filtered = LibraryVisibilityPolicy.filterArtists(
            artists,
            memberTracks: [member],
            relatedArtistIds: [30]
        )
        #expect(filtered.compactMap(\.id) == [30])
        #expect(LibraryVisibilityPolicy.filterArtists(artists, memberTracks: [member]).isEmpty)
    }
}

@Suite("艺术家关联查询（track.artist_id + track_artist）")
struct ArtistRelatedIdsTests {
    @Test("按曲目 stableId 取全部关联歌手 id，含仅存在于 track_artist 的协作歌手")
    func relatedArtistIdsUnion() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE track (id INTEGER PRIMARY KEY, stable_id TEXT NOT NULL UNIQUE, artist_id INTEGER)")
            try db.execute(sql: """
                CREATE TABLE track_artist (
                    track_stable_id TEXT NOT NULL,
                    artist_id INTEGER NOT NULL,
                    position INTEGER NOT NULL DEFAULT 0
                )
            """)
            try db.execute(sql: "INSERT INTO track (stable_id, artist_id) VALUES ('a', 10)")
            try db.execute(sql: "INSERT INTO track (stable_id, artist_id) VALUES ('b', NULL)")
            try db.execute(sql: "INSERT INTO track_artist (track_stable_id, artist_id, position) VALUES ('a', 20, 1)")
            try db.execute(sql: "INSERT INTO track_artist (track_stable_id, artist_id, position) VALUES ('b', 30, 0)")
            try db.execute(sql: "INSERT INTO track_artist (track_stable_id, artist_id, position) VALUES ('other', 99, 0)")
        }
        let manager = DatabaseManager(dbWriter: queue)
        let ids = try manager.getArtistIds(forTrackStableIds: ["a", "b"])
        #expect(ids == [10, 20, 30])
        #expect(try manager.getArtistIds(forTrackStableIds: []).isEmpty)
    }
}

@Suite("DeleteSettings.includeServerTracksInLibrary 解码兜底")
struct IncludeServerTracksSettingTests {
    @Test("默认关；老设置文件缺 key 解码为 false，不整份失败")
    func legacySettingsDecodeToFalse() throws {
        #expect(DeleteSettings().includeServerTracksInLibrary == false)
        let legacy = try JSONDecoder().decode(DeleteSettings.self, from: Data("{}".utf8))
        #expect(legacy.includeServerTracksInLibrary == false)
    }

    @Test("显式开启值可往返")
    func roundTripsTrue() throws {
        var settings = DeleteSettings()
        settings.includeServerTracksInLibrary = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(DeleteSettings.self, from: data)
        #expect(decoded.includeServerTracksInLibrary == true)
    }
}

@Suite("可见性接入形状契约（源码扫描）")
struct LibraryVisibilityShapeContractTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("主曲库读取入口与消费点统一走 LibraryVisibilityPolicy")
    func consumersUsePolicy() throws {
        #expect(try source("TingFi/Services/LibraryVisibilityPolicy.swift").contains("TrackSourceRules.isNetwork"))
        let reads = try source("TingFi/Services/LibraryReads.swift")
        #expect(reads.contains("static func mainLibraryTracks()"))
        #expect(reads.contains("LibraryVisibilityPolicy.filterMainLibrary"))
        #expect(reads.contains("try DatabaseManager.shared.getAllTracks()"))
        #expect(try source("TingFi/ContentView.swift").contains("LibraryReads.mainLibraryTracks()"))
        let facts = try source("TingFi/Services/MacLibraryFactsStore.swift")
        #expect(facts.contains("LibraryVisibilityPolicy.filterMainLibrary"))
        #expect(facts.contains("LibraryVisibilityPolicy.filterAlbums"))
        #expect(facts.contains("LibraryVisibilityPolicy.filterArtists"))
        #expect(try source("TingFi/Services/SmartPlaylistRuleStore.swift").contains("LibraryReads.mainLibraryTracks()"))
        #expect(try source("TingFi/Services/RecommendationEngine.swift").contains("LibraryVisibilityPolicy.filterMainLibrary"))
        #expect(try source("TingFi/Services/RecommendationV3DataSource.swift").contains("LibraryVisibilityPolicy.filterMainLibrary"))
        #expect(try source("TingFi/Services/SmartPlaylistStore.swift").contains("LibraryVisibilityPolicy.filterMainLibrary"))
        #expect(try source("TingFi/Views/Albums/AlbumViews+AlbumDetail.swift").contains("LibraryVisibilityPolicy.filterMainLibrary"))
        #expect(try source("TingFi/Views/Artists/ArtistDetailScreen.swift").contains("LibraryVisibilityPolicy.filterMainLibrary"))
    }

    @Test("DatabaseManager.getAllTracks 语义未被全局过滤改写")
    func allTracksStaysFullRows() throws {
        let source = try self.source("TingFi/Services/DatabaseManager+TracksRead.swift")
        #expect(!source.contains("LibraryVisibilityPolicy"))
        #expect(source.contains("Track.order(Column(\"id\").desc).fetchAll(db)"))
    }

    @Test("设置开关：Mac 目录注册条目 + 设置页锚点 + iOS 设置同字段")
    func settingsUIShape() throws {
        let catalog = try source("TingFi/Mac/MacSettingsCatalog.swift")
        #expect(catalog.contains("settings.networkLibrary.includeServerTracks"))
        #expect(catalog.contains("settings_include_server_tracks"))
        let macPage = try source("TingFi/Mac/MacNetworkLibrarySettingsView.swift")
        #expect(macPage.contains(".settingsAnchor(MacSettingsCatalog.networkLibraryIncludeServerTracks)"))
        #expect(macPage.contains("includeServerTracksInLibrary"))
        #expect(try source("TingFi/Views/Utility/SettingsView.swift").contains("includeServerTracksInLibrary"))
        #expect(try source("TingFi/Models/SettingsModels.swift").contains("var includeServerTracksInLibrary: Bool = false"))
        #expect(try source("TingFi/Models/SettingsModels.swift").contains("forKey: .includeServerTracksInLibrary"))
    }

    @Test("搜索先过滤再 limit；CarPlay 与自动歌单展示统一走主曲库过滤")
    func searchLimitAndSmartPlaylistDisplayUsePolicy() throws {
        let reads = try source("TingFi/Services/LibraryReads.swift")
        #expect(reads.contains("DatabaseManager.shared.searchTracks(query: query)"))
        #expect(reads.contains("DatabaseManager.shared.searchArtists(query: query)"))
        #expect(reads.contains("DatabaseManager.shared.searchAlbums(query: query)"))
        #expect(reads.contains("getArtistIds("))
        #expect(reads.contains("forTrackStableIds:"))
        #expect(reads.contains("Array(visible.prefix(limit))"))
        let carplay = try source("TingFi/CarPlay+SmartPlaylists.swift")
        #expect(carplay.contains("SmartPlaylistStore.mainLibraryRecentAddedTracks()"))
        #expect(carplay.contains("SmartPlaylistStore.mainLibraryRecentPlayedTracks()"))
        #expect(carplay.contains("SmartPlaylistStore.mainLibraryTopPlayedTracks()"))
        #expect(carplay.contains("SmartPlaylistStore.mainLibraryTracks(inDecade:"))
        #expect(carplay.contains("SmartPlaylistStore.mainLibraryDecadeBuckets()"))
        #expect(!carplay.contains("SmartPlaylistStore.recentAddedTracks("))
        #expect(!carplay.contains("SmartPlaylistStore.recentPlayedTracks("))
        #expect(!carplay.contains("LibraryVisibilityPolicy.filterMainLibrary"))
        let store = try source("TingFi/Services/SmartPlaylistStore.swift")
        #expect(store.contains("static func mainLibraryCardInfos()"))
        #expect(store.contains("static func mainLibraryDecadeBuckets()"))
        #expect(store.contains("static func mainLibraryCoverTracks("))
        #expect(store.contains("static func mainLibraryRecentAddedTracks("))
        #expect(store.contains("static func mainLibraryRecentPlayedTracks("))
        #expect(store.contains("static func mainLibraryTopPlayedTracks("))
        #expect(store.contains("static func mainLibraryTracks(inDecade key:"))
        #expect(try source("TingFi/Views/Playlists/PlaylistsScreen.swift").contains("SmartPlaylistStore.mainLibraryCardInfos()"))
        #expect(try source("TingFi/Views/Playlists/SmartPlaylistCardView.swift").contains("SmartPlaylistStore.mainLibraryCoverTracks("))
        let detail = try source("TingFi/Views/Playlists/SmartPlaylistDetailScreen.swift")
        #expect(detail.contains("SmartPlaylistStore.mainLibraryRecentAddedTracks()"))
        #expect(detail.contains("SmartPlaylistStore.mainLibraryRecentPlayedTracks()"))
        #expect(detail.contains("SmartPlaylistStore.mainLibraryTopPlayedTracks()"))
        #expect(detail.contains("SmartPlaylistStore.mainLibraryTracks(inDecade:"))
        #expect(detail.contains("SmartPlaylistStore.mainLibraryDecadeBuckets()"))
        #expect(!detail.contains("SmartPlaylistStore.recentAddedTracks("))
        #expect(!detail.contains("SmartPlaylistStore.recentPlayedTracks("))
        let macSmart = try source("TingFi/Mac/MacSmartPlaylistViews.swift")
        #expect(macSmart.contains("SmartPlaylistStore.mainLibraryRecentAddedTracks()"))
        #expect(macSmart.contains("SmartPlaylistStore.mainLibraryRecentPlayedTracks()"))
        #expect(macSmart.contains("SmartPlaylistStore.mainLibraryTopPlayedTracks()"))
        #expect(macSmart.contains("SmartPlaylistStore.mainLibraryTracks(inDecade:"))
        #expect(macSmart.contains("SmartPlaylistStore.mainLibraryCardInfos()"))
        #expect(macSmart.contains("SmartPlaylistStore.mainLibraryDecadeBuckets()"))
        #expect(!macSmart.contains("SmartPlaylistStore.recentAddedTracks("))
        #expect(!macSmart.contains("SmartPlaylistStore.recentPlayedTracks("))
        let resolver = try source("TingFi/Services/SmartPlaylistSourceResolver.swift")
        #expect(resolver.contains("SmartPlaylistStore.mainLibraryRecentAddedTracks(from: db"))
        #expect(resolver.contains("SmartPlaylistStore.mainLibraryRecentPlayedTracks(from: db"))
        #expect(resolver.contains("SmartPlaylistStore.mainLibraryTopPlayedTracks(from: db"))
        #expect(!resolver.contains("SmartPlaylistStore.recentAddedTracks(from: db"))
        #expect(!resolver.contains("SmartPlaylistStore.recentPlayedTracks(from: db"))
    }

    @Test("新增服务器曲目开关文案在全部 8 个 lproj 存在")
    func localizationKeysExistInAllLocales() throws {
        let locales = ["en", "es", "fr", "ja", "ko", "ru", "zh-Hans", "zh-Hant"]
        let keys = ["settings_include_server_tracks", "settings_include_server_tracks_footer"]
        for locale in locales {
            let text = try source("TingFi/Resources/\(locale).lproj/Localizable.strings")
            for key in keys {
                #expect(text.contains("\"\(key)\" ="), "\(locale) 缺 key：\(key)")
            }
        }
    }
}
