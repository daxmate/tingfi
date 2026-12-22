//
//  NetworkLibraryOrphanCleanupTests.swift
//  TingFiTests
//
//  网络曲库入库行清理（2026-12-22）：删除服务器 / 入库根变更后的行与引用清理 +
//  入口接线形状守卫。夹具镜像 WebDAVLibraryTests / SMBLibraryTests 的内存 DatabaseManager。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

// MARK: - 夹具

private struct NetworkLibraryCleanupFixture {
    let manager: DatabaseManager
    let queue: DatabaseQueue

    init() throws {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        self.queue = queue
        self.manager = manager
    }

    static func webDAVServer(root: String = "music") -> WebDAVServer {
        WebDAVServer(
            displayName: "NAS",
            serverURL: "http://nas.local:8081/dav",
            username: "u",
            libraryRootPath: root
        )
    }

    static func smbServer(rootPath: String = "music", share: String = "Music") -> SMBServer {
        SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: share,
            username: "u",
            rootPath: rootPath
        )
    }

    func insertWebDAVRows(server: WebDAVServer, host: String, paths: [String]) throws {
        try manager.applyWebDAVLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: host,
            changes: paths.map {
                .insert(WebDAVLibraryRemoteFile(remotePath: $0, size: 1, lastModified: nil))
            }
        )
    }

    func insertSMBRows(server: SMBServer, paths: [String]) throws {
        let base = try #require(SMBIdentity.baseURL(for: server))
        let host = WebDAVCacheLayout.hostComponent(baseURL: base)
        try manager.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: host,
            changes: paths.map {
                .insert(WebDAVLibraryRemoteFile(remotePath: $0, size: 1, lastModified: nil))
            }
        )
    }

    func insertLocalTrack(stableId: String = "local:1", path: String = "local/song.mp3") throws {
        let track = Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: "Local",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: 1,
            modificationDate: nil,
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
        try manager.upsertTrack(track)
    }

    func insertArtistLink(stableId: String) throws -> Int64 {
        let artist = try manager.upsertArtist(name: "Artist")
        let artistId = try #require(artist.id)
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO track_artist (track_stable_id, artist_id, position) VALUES (?, ?, 0)",
                arguments: [stableId, artistId]
            )
        }
        return artistId
    }

    func insertPlayHistory(stableId: String, playedAt: Int64) throws {
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO play_history (track_stable_id, played_at, play_duration_ms) VALUES (?, ?, 0)",
                arguments: [stableId, playedAt]
            )
        }
    }

    func countRows(table: String, stableId: String) throws -> Int {
        try queue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM \(table) WHERE track_stable_id = ?",
                arguments: [stableId]
            ) ?? -1
        }
    }
}

// MARK: - 删除服务器

struct NetworkLibraryCleanupServerDeletionTests {
    @Test("删除 WebDAV 服务器：该服务器行与四张引用表全清；别的服务器 / 本地行不动")
    func deleteWebDAVServerCleansOnlyThatServer() throws {
        let fixture = try NetworkLibraryCleanupFixture()
        let serverA = NetworkLibraryCleanupFixture.webDAVServer()
        let serverB = NetworkLibraryCleanupFixture.webDAVServer()
        try fixture.insertWebDAVRows(server: serverA, host: "nas-a", paths: ["music/a.mp3", "music/b.flac"])
        try fixture.insertWebDAVRows(server: serverB, host: "nas-b", paths: ["music/c.mp3"])
        try fixture.insertLocalTrack()

        let rowsA = try fixture.manager.webDAVLibraryRows(serverID: serverA.id.uuidString)
        let rowsB = try fixture.manager.webDAVLibraryRows(serverID: serverB.id.uuidString)
        let removedID = try #require(rowsA.first?.stableId)
        let keptID = try #require(rowsB.first?.stableId)

        try fixture.manager.addToFavorites(trackStableId: removedID)
        try fixture.manager.addToFavorites(trackStableId: keptID)
        try fixture.manager.addToFavorites(trackStableId: "local:1")
        let playlist = try fixture.manager.createPlaylist(title: "P1")
        let playlistId = try #require(playlist.id)
        try fixture.manager.addToPlaylist(playlistId: playlistId, trackStableId: removedID)
        try fixture.manager.addToPlaylist(playlistId: playlistId, trackStableId: keptID)
        _ = try fixture.insertArtistLink(stableId: removedID)
        _ = try fixture.insertArtistLink(stableId: keptID)
        try fixture.insertPlayHistory(stableId: removedID, playedAt: 100)
        try fixture.insertPlayHistory(stableId: removedID, playedAt: 200)
        try fixture.insertPlayHistory(stableId: keptID, playedAt: 300)

        let removed = NetworkLibraryOrphanCleanup.webDAVServerDeleted(
            serverID: serverA.id.uuidString,
            database: fixture.manager
        )
        #expect(removed == 2)

        #expect(try fixture.manager.webDAVLibraryRows(serverID: serverA.id.uuidString).isEmpty)
        for row in rowsA {
            #expect(try fixture.manager.getTrack(byStableId: row.stableId) == nil)
            #expect(try fixture.manager.isFavorite(trackStableId: row.stableId) == false)
            #expect(try fixture.countRows(table: "track_artist", stableId: row.stableId) == 0)
            #expect(try fixture.countRows(table: "play_history", stableId: row.stableId) == 0)
        }
        #expect(try fixture.manager.getPlaylistItems(playlistId: playlistId).map(\.trackStableId) == [keptID])
        // 别的服务器 / 本地行与引用原样保留
        #expect(try fixture.manager.webDAVLibraryRows(serverID: serverB.id.uuidString).map(\.stableId) == [keptID])
        #expect(try fixture.manager.getTrack(byStableId: "local:1") != nil)
        #expect(try fixture.manager.isFavorite(trackStableId: keptID))
        #expect(try fixture.manager.isFavorite(trackStableId: "local:1"))
        #expect(try fixture.countRows(table: "track_artist", stableId: keptID) == 1)
        #expect(try fixture.countRows(table: "play_history", stableId: keptID) == 1)
    }

    @Test("删除 SMB 服务器：smb 行与引用清掉，WebDAV / 本地行不动")
    func deleteSMBServerCleansOnlySMBRows() throws {
        let fixture = try NetworkLibraryCleanupFixture()
        let smbServer = NetworkLibraryCleanupFixture.smbServer()
        try fixture.insertSMBRows(server: smbServer, paths: ["Music/music/a.mp3", "Music/music/b.mp3"])
        let webdavServer = NetworkLibraryCleanupFixture.webDAVServer()
        try fixture.insertWebDAVRows(server: webdavServer, host: "nas-a", paths: ["music/w.mp3"])
        try fixture.insertLocalTrack()

        let smbRows = try fixture.manager.smbLibraryRows(serverID: smbServer.id.uuidString)
        #expect(smbRows.count == 2)
        let removedID = try #require(smbRows.first?.stableId)
        try fixture.manager.addToFavorites(trackStableId: removedID)

        let removed = NetworkLibraryOrphanCleanup.smbServerDeleted(
            serverID: smbServer.id.uuidString,
            database: fixture.manager
        )
        #expect(removed == 2)
        #expect(try fixture.manager.smbLibraryRows(serverID: smbServer.id.uuidString).isEmpty)
        #expect(try fixture.manager.isFavorite(trackStableId: removedID) == false)
        #expect(try fixture.manager.webDAVLibraryRows(serverID: webdavServer.id.uuidString).count == 1)
        #expect(try fixture.manager.getTrack(byStableId: "local:1") != nil)
    }
}

// MARK: - 入库根变更

struct NetworkLibraryCleanupRootChangeTests {
    @Test("WebDAV 入库根变更：新根内保留、根外删除；新根为空删全部")
    func webDAVRootChangePrunesRows() throws {
        let fixture = try NetworkLibraryCleanupFixture()
        var server = NetworkLibraryCleanupFixture.webDAVServer(root: "old")
        let otherServer = NetworkLibraryCleanupFixture.webDAVServer(root: "music")
        try fixture.insertWebDAVRows(
            server: server,
            host: "nas-a",
            paths: ["old/a.mp3", "new/b.mp3", "newer/c.mp3"]
        )
        try fixture.insertWebDAVRows(server: otherServer, host: "nas-b", paths: ["music/other.mp3"])
        try fixture.insertLocalTrack()

        server.libraryRootPath = "new"
        let firstRemoved = NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged(
            server: server,
            database: fixture.manager
        )
        #expect(firstRemoved == 2)
        let remaining = try fixture.manager.webDAVLibraryRows(serverID: server.id.uuidString)
        #expect(remaining.compactMap(\.remotePath) == ["new/b.mp3"])
        #expect(try fixture.manager.webDAVLibraryRows(serverID: otherServer.id.uuidString).count == 1)
        #expect(try fixture.manager.getTrack(byStableId: "local:1") != nil)

        server.libraryRootPath = ""
        let secondRemoved = NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged(
            server: server,
            database: fixture.manager
        )
        #expect(secondRemoved == 1)
        #expect(try fixture.manager.webDAVLibraryRows(serverID: server.id.uuidString).isEmpty)
    }

    @Test("SMB 入库根变更：新根内保留、根外删除；新根为空删全部")
    func smbRootChangePrunesRows() throws {
        let fixture = try NetworkLibraryCleanupFixture()
        var server = NetworkLibraryCleanupFixture.smbServer(rootPath: "old")
        let otherServer = NetworkLibraryCleanupFixture.smbServer(rootPath: "music", share: "Other")
        try fixture.insertSMBRows(
            server: server,
            paths: ["Music/old/a.mp3", "Music/new/b.mp3", "Music/newer/c.mp3"]
        )
        try fixture.insertSMBRows(server: otherServer, paths: ["Other/music/other.mp3"])
        let webdavServer = NetworkLibraryCleanupFixture.webDAVServer()
        try fixture.insertWebDAVRows(server: webdavServer, host: "nas-a", paths: ["music/w.mp3"])
        try fixture.insertLocalTrack()

        server.rootPath = "new"
        let firstRemoved = NetworkLibraryOrphanCleanup.smbLibraryRootChanged(
            server: server,
            database: fixture.manager
        )
        #expect(firstRemoved == 2)
        let remaining = try fixture.manager.smbLibraryRows(serverID: server.id.uuidString)
        #expect(remaining.compactMap(\.remotePath) == ["Music/new/b.mp3"])
        #expect(try fixture.manager.smbLibraryRows(serverID: otherServer.id.uuidString).count == 1)
        #expect(try fixture.manager.webDAVLibraryRows(serverID: webdavServer.id.uuidString).count == 1)
        #expect(try fixture.manager.getTrack(byStableId: "local:1") != nil)

        server.rootPath = ""
        let secondRemoved = NetworkLibraryOrphanCleanup.smbLibraryRootChanged(
            server: server,
            database: fixture.manager
        )
        #expect(secondRemoved == 1)
        #expect(try fixture.manager.smbLibraryRows(serverID: server.id.uuidString).isEmpty)
    }
}

// MARK: - 形状守卫（入口接线 / 唯一实现）

struct NetworkLibraryCleanupShapeTests {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 极简注释剥离：形状扫描忽略注释里的符号（避免注释假阳性 / 注掉调用仍绿）。
    private static func strippingComments(_ source: String) -> String {
        let chars = Array(source)
        var out = ""
        var i = 0
        var blockDepth = 0
        var inString = false
        var escaped = false
        while i < chars.count {
            let c = chars[i]
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            if blockDepth > 0 {
                if c == "/", next == "*" {
                    blockDepth += 1
                    i += 2
                    continue
                }
                if c == "*", next == "/" {
                    blockDepth -= 1
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            if inString {
                out.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "/", next == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/", next == "*" {
                blockDepth = 1
                i += 2
                continue
            }
            if c == "\"" { inString = true }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func code(_ relativePath: String) throws -> String {
        strippingComments(try source(relativePath))
    }

    @Test("四个删除入口都调用清理（防漏接）")
    func deleteEntryPointsCallCleanup() throws {
        let entries: [(String, String)] = [
            ("TingFi/Mac/MacWebDAVSettingsView.swift", "NetworkLibraryOrphanCleanup.webDAVServerDeleted("),
            ("TingFi/Views/OnlineLibrary/WebDAVSettingsView.swift", "NetworkLibraryOrphanCleanup.webDAVServerDeleted("),
            ("TingFi/Mac/MacSMBSettingsView.swift", "NetworkLibraryOrphanCleanup.smbServerDeleted("),
            ("TingFi/Views/OnlineLibrary/SMBSettingsView.swift", "NetworkLibraryOrphanCleanup.smbServerDeleted("),
        ]
        for (path, marker) in entries {
            let text = try Self.code(path)
            #expect(text.contains(marker), "删除入口漏接清理：\(path)")
        }
    }

    @Test("入库根变更入口都调用清理（设置页 persist + 浏览页 setLibraryRoot）")
    func rootChangeEntryPointsCallCleanup() throws {
        let entries: [(String, String)] = [
            ("TingFi/Mac/MacWebDAVSettingsView.swift", "NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged("),
            ("TingFi/Views/OnlineLibrary/WebDAVSettingsView.swift",
             "NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged("),
            ("TingFi/Services/WebDAV/WebDAVBrowserModel.swift",
             "NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged("),
            ("TingFi/Mac/MacSMBSettingsView.swift", "NetworkLibraryOrphanCleanup.smbLibraryRootChanged("),
            ("TingFi/Views/OnlineLibrary/SMBSettingsView.swift", "NetworkLibraryOrphanCleanup.smbLibraryRootChanged("),
        ]
        for (path, marker) in entries {
            let text = try Self.code(path)
            #expect(text.contains(marker), "入库根变更入口漏接清理：\(path)")
        }
    }

    @Test("清理实现唯一：实现符号只在服务文件，调用点白名单只有约定入口")
    func singleImplementationWhitelist() throws {
        let serviceFile = "TingFi/Services/NetworkLibraryOrphanCleanup.swift"
        let directory = Self.repositoryRoot.appendingPathComponent("TingFi")
        let enumerator = try #require(
            FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        )
        let prefix = Self.repositoryRoot.path + "/"
        var implementationFiles: [String] = []
        var callerFiles: Set<String> = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = url.path.replacingOccurrences(of: prefix, with: "")
            let text = Self.strippingComments(try String(contentsOf: url, encoding: .utf8))
            let definesImplementation = [
                "enum NetworkLibraryOrphanCleanup",
                "static func webDAVServerDeleted",
                "static func smbServerDeleted",
                "static func webDAVLibraryRootChanged",
                "static func smbLibraryRootChanged",
            ].contains { text.contains($0) }
            if definesImplementation {
                implementationFiles.append(relative)
            }
            if text.contains("NetworkLibraryOrphanCleanup.") {
                callerFiles.insert(relative)
            }
        }
        #expect(implementationFiles == [serviceFile])
        let expectedCallers: Set<String> = [
            "TingFi/Mac/MacWebDAVSettingsView.swift",
            "TingFi/Mac/MacSMBSettingsView.swift",
            "TingFi/Views/OnlineLibrary/WebDAVSettingsView.swift",
            "TingFi/Views/OnlineLibrary/SMBSettingsView.swift",
            "TingFi/Services/WebDAV/WebDAVBrowserModel.swift",
        ]
        #expect(callerFiles == expectedCallers)
    }
}
