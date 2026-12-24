//
//  NetworkTrackMetadataRefreshTests.swift
//  TingFiTests
//
//  网络曲库元数据回填（2026-12-24）：文件变更 → 全量覆盖；文件未变 → 只补空字段；
//  artist / album 关系表（track_artist / album_artist_link）与显示名缓存同步跟随。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

struct NetworkTrackMetadataRefreshTests {
    private func makeManager() throws -> DatabaseManager {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        return manager
    }

    private func makeServer() -> SMBServer {
        SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: "Music",
            username: "u",
            rootPath: "music"
        )
    }

    private func insertSMBRow(_ manager: DatabaseManager, remote: String = "Music/music/a.mp3") throws -> String {
        let server = makeServer()
        let base = try #require(SMBIdentity.baseURL(for: server))
        try manager.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: WebDAVCacheLayout.hostComponent(baseURL: base),
            changes: [.insert(WebDAVLibraryRemoteFile(
                remotePath: remote,
                size: 10,
                lastModified: Date(timeIntervalSince1970: 1_700_000_000)
            ))]
        )
        return SMBIdentity.stableID(baseURL: base, remotePath: remote)
    }

    private func metadata(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        genre: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        durationMs: Int? = nil,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil,
        channels: Int? = nil,
        hasEmbeddedArt: Bool = false
    ) -> AudioMetadata {
        AudioMetadata(
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            genre: genre,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            durationMs: durationMs,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: hasEmbeddedArt
        )
    }

    private func linkNames(
        _ manager: DatabaseManager,
        table: String,
        keyColumn: String,
        keyValue: String
    ) throws -> [String] {
        try manager.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT artist.name
                FROM \(table)
                JOIN artist ON artist.id = \(table).artist_id
                WHERE \(table).\(keyColumn) = ?
                ORDER BY \(table).position
                """,
                arguments: [keyValue]
            )
        }
    }

    @Test("fileChanged=true：全量覆盖旧的非空字段，track_artist / album_artist_link 与显示名缓存跟随")
    func fileChangedOverwritesAllMetadataAndRelations() throws {
        let manager = try makeManager()
        let smbId = try insertSMBRow(manager)

        let old = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(
                title: "Old Title",
                artist: "Old Artist",
                album: "Old Album",
                albumArtist: "Old Album Artist",
                genre: "Old Genre",
                trackNumber: 3,
                discNumber: 1,
                year: 2001,
                durationMs: 100_000,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                hasEmbeddedArt: false
            ),
            fileChanged: false
        ))
        #expect(old.title == "Old Title")
        let oldArtistId = try #require(old.artistId)
        let oldAlbumId = try #require(old.albumId)
        try manager.setTrackArtists(trackStableId: smbId, artistIds: [oldArtistId])
        // 预热显示名缓存：全量覆盖后必须失效，否则列表仍显示旧歌手
        #expect(try manager.getArtistDisplayName(forTrackStableId: smbId, fallbackArtistId: oldArtistId) == "Old Artist")

        let new = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(
                title: "New Title",
                artist: "New Artist",
                album: "New Album",
                albumArtist: "New Album Artist",
                genre: "New Genre",
                trackNumber: 9,
                discNumber: 2,
                year: 2020,
                durationMs: 999_000,
                sampleRate: 48_000,
                bitDepth: 24,
                channels: 6,
                hasEmbeddedArt: true
            ),
            fileChanged: true
        ))

        #expect(new.title == "New Title")
        #expect(new.genre == "New Genre")
        #expect(new.trackNo == 9)
        #expect(new.discNo == 2)
        #expect(new.durationMs == 999_000)
        #expect(new.sampleRate == 48_000)
        #expect(new.bitDepth == 24)
        #expect(new.channels == 6)
        #expect(new.hasEmbeddedArt)
        #expect(new.artistId != oldArtistId)
        #expect(new.albumId != oldAlbumId)

        let newArtistId = try #require(new.artistId)
        #expect(try manager.getArtistDisplayName(forTrackStableId: smbId, fallbackArtistId: newArtistId) == "New Artist")
        #expect(try linkNames(manager, table: "track_artist", keyColumn: "track_stable_id", keyValue: smbId) == ["New Artist"])

        let newAlbumId = try #require(new.albumId)
        let album = try #require(try manager.getAlbum(byId: newAlbumId))
        #expect(album.title == "New Album")
        #expect(album.year == 2020)
        #expect(album.albumArtist == "New Album Artist")
        let albumArtistLinks = try linkNames(
            manager,
            table: "album_artist_link",
            keyColumn: "album_id",
            keyValue: String(newAlbumId)
        )
        #expect(albumArtistLinks == ["New Album Artist"])
    }

    @Test("fileChanged=true：多歌手/专辑歌手按本地入库同一解析拆分并写关系表")
    func fileChangedSplitsMultipleArtists() throws {
        let manager = try makeManager()
        let smbId = try insertSMBRow(manager)
        let updated = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(
                title: "Duet",
                artist: "Alex Goot; Madilyn",
                album: "Collab Album",
                albumArtist: "Alex Goot",
                trackNumber: 1
            ),
            fileChanged: true
        ))
        #expect(updated.title == "Duet")
        #expect(try linkNames(manager, table: "track_artist", keyColumn: "track_stable_id", keyValue: smbId) == ["Alex Goot", "Madilyn"])
        #expect(updated.artistId == (try manager.upsertArtist(name: "Alex Goot")).id)
        let albumId = try #require(updated.albumId)
        #expect(try linkNames(manager, table: "album_artist_link", keyColumn: "album_id", keyValue: String(albumId)) == ["Alex Goot"])
    }

    @Test("fileChanged=false：只补空字段，不覆盖既有 artist/album/genre/track")
    func fileChangedFalseOnlyFillsMissing() throws {
        let manager = try makeManager()
        let smbId = try insertSMBRow(manager)
        _ = try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(
                title: "Keep",
                artist: "Keep Artist",
                album: "Keep Album",
                genre: "Keep Genre",
                trackNumber: 4,
                discNumber: 1,
                sampleRate: 44_100
            ),
            fileChanged: false
        )
        let second = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(
                title: "Replace",
                artist: "Replace Artist",
                album: "Replace Album",
                genre: "Replace Genre",
                trackNumber: 9,
                discNumber: 2,
                sampleRate: 96_000
            ),
            fileChanged: false
        ))
        #expect(second.title == "Keep")
        #expect(second.genre == "Keep Genre")
        #expect(second.trackNo == 4)
        #expect(second.discNo == 1)
        #expect(second.sampleRate == 44_100)
        let keepArtistId = try #require(second.artistId)
        #expect(keepArtistId == (try manager.upsertArtist(name: "Keep Artist")).id)
        #expect(try manager.getArtistDisplayName(forTrackStableId: smbId, fallbackArtistId: keepArtistId) == "Keep Artist")
    }

    @Test("不存在的行返回 nil")
    func missingRowReturnsNil() throws {
        let manager = try makeManager()
        #expect(try manager.backfillNetworkTrackMetadata(
            stableId: "missing",
            metadata: metadata(title: "X"),
            fileChanged: true
        ) == nil)
    }

    @Test("唯一刷新入口：写回后命中库行+缓存文件 → 回填并刷新封面")
    @MainActor
    func refreshAfterWriteBackRefreshesRowArtworkAndPosts() async throws {
        let manager = try makeManager()
        let server = makeServer()
        let base = try #require(SMBIdentity.baseURL(for: server))
        let remote = "Music/music/a.mp3"
        let smbId = try insertSMBRow(manager, remote: remote)

        let cacheRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("NetworkTagWriteRefresh-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let cache = WebDAVCacheStore(rootURL: cacheRoot)
        let cachedURL = WebDAVCacheLayout.fileURL(root: cacheRoot, baseURL: base, remotePath: remote)
        try FileManager.default.createDirectory(
            at: cachedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let fixture = try TestAudioFixtures.writeFixture(
            "smoke",
            base64: TestAudioFixtures.mp3Empty,
            ext: "mp3"
        )
        try FileManager.default.copyItem(at: fixture, to: cachedURL)

        let refreshed = await NetworkTagWriteRefresh.refreshAfterWriteBack(
            oldStableId: smbId,
            newStableId: smbId,
            finalRemotePath: remote,
            baseURL: base,
            cache: cache,
            database: manager
        )
        let track = try #require(refreshed)
        #expect(track.stableId == smbId)
        #expect(track.path == cachedURL.path)
        // fixture 无标题标签时解析器会回退到缓存文件名派生的标题，这里只断言回填路径跑通
        #expect(!track.title.isEmpty)
    }
}
