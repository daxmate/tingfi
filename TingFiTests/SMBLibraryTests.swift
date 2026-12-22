//
//  SMBLibraryTests.swift
//  TingFiTests
//
//  网络曲库 SMB 批次 SMB-4（2026-12-22）：入库纯逻辑 / 旧库迁移 / 落库与删除 /
//  元数据回填通用化 / 同步排除 / mock 扫描器 / 播放解析（缓存命中与 mock 下载）。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

// MARK: - 来源判据

struct SMBTrackSourceRulesTests {
    @Test("TrackSourceRules：smb 来源 / 网络判据 / 同步排除")
    func sourceRules() {
        #expect(TrackSourceRules.isSMB(source: TrackSource.smb.rawValue))
        #expect(!TrackSourceRules.isSMB(source: TrackSource.webdav.rawValue))
        #expect(!TrackSourceRules.isSMB(source: nil))
        #expect(TrackSourceRules.isNetwork(source: TrackSource.webdav.rawValue))
        #expect(TrackSourceRules.isNetwork(source: TrackSource.smb.rawValue))
        #expect(!TrackSourceRules.isNetwork(source: TrackSource.local.rawValue))
        #expect(!TrackSourceRules.isNetwork(source: nil))
        #expect(TrackSourceRules.isLocal(source: TrackSource.local.rawValue))
        #expect(TrackSourceRules.isLocal(source: nil))
        #expect(!TrackSourceRules.isLocal(source: TrackSource.smb.rawValue))
        // WebDAV 语义保持只判 webdav
        #expect(TrackSourceRules.isWebDAV(source: TrackSource.webdav.rawValue))
        #expect(!TrackSourceRules.isWebDAV(source: TrackSource.smb.rawValue))
        // 同步排除：网络行（webdav / smb）都不可同步
        #expect(TrackSourceRules.isSyncable(source: TrackSource.local.rawValue))
        #expect(TrackSourceRules.isSyncable(source: nil))
        #expect(!TrackSourceRules.isSyncable(source: TrackSource.webdav.rawValue))
        #expect(!TrackSourceRules.isSyncable(source: TrackSource.smb.rawValue))
    }

    @Test("Track 扩展：isSMB / isNetworkLibrary 跟随 source")
    func trackExtensionFlags() {
        var track = Track(
            id: nil,
            stableId: "s",
            albumId: nil,
            artistId: nil,
            title: "t",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "Music/music/a.mp3",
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
        #expect(!track.isSMB)
        #expect(!track.isNetworkLibrary)
        track.source = TrackSource.smb.rawValue
        #expect(track.isSMB)
        #expect(track.isNetworkLibrary)
        #expect(!track.isWebDAV)
    }
}

// MARK: - 迁移

struct SMBLibraryMigrationTests {
    @Test("旧库补列：smb_server_id 可空且幂等；旧 JSON 仍可解码")
    func addsSMBColumnToLegacyTrackTable() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE track (id INTEGER PRIMARY KEY, stable_id TEXT NOT NULL UNIQUE, title TEXT NOT NULL, path TEXT NOT NULL)
            """)
            try db.execute(sql: """
                INSERT INTO track (stable_id, title, path) VALUES ('old', 'Old', 'a.mp3')
            """)
            try DatabaseManager.addTrackWebDAVColumnsIfNeeded(db)
            try DatabaseManager.addTrackWebDAVColumnsIfNeeded(db)
            let columns = Set(try db.columns(in: "track").map(\.name))
            #expect(columns.contains("source"))
            #expect(columns.contains("webdav_server_id"))
            #expect(columns.contains("smb_server_id"))
            #expect(columns.contains("remote_path"))
            let source = try String.fetchOne(db, sql: "SELECT source FROM track WHERE stable_id = 'old'")
            #expect(source == "local")
            let smbID = try String.fetchOne(db, sql: "SELECT smb_server_id FROM track WHERE stable_id = 'old'")
            #expect(smbID == nil)
        }
        let legacyJSON = """
        {"stable_id":"abc","title":"T","path":"a.mp3","has_embedded_art":false}
        """
        let decoded = try JSONDecoder().decode(Track.self, from: Data(legacyJSON.utf8))
        #expect(decoded.smbServerId == nil)
        #expect(decoded.source == "local")

        let smbJSON = """
        {"stable_id":"smb:x:y","title":"T","path":"Music/music/a.mp3","has_embedded_art":false,
         "source":"smb","smb_server_id":"server-uuid","remote_path":"Music/music/a.mp3"}
        """
        let decodedSMB = try JSONDecoder().decode(Track.self, from: Data(smbJSON.utf8))
        #expect(decodedSMB.smbServerId == "server-uuid")
        #expect(decodedSMB.isSMB)
        #expect(decodedSMB.remotePath == "Music/music/a.mp3")
    }
}

// MARK: - 落库 / 删除 / 回填 / 同步排除

struct SMBLibraryDatabaseTests {
    private func makeManager() throws -> (DatabaseManager, DatabaseQueue) {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        return (manager, queue)
    }

    private func makeServer(rootPath: String = "music") -> SMBServer {
        SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: "Music",
            username: "u",
            rootPath: rootPath
        )
    }

    private func remoteFile(_ path: String, size: Int64?, mtime: TimeInterval = 1_700_000_000) -> WebDAVLibraryRemoteFile {
        WebDAVLibraryRemoteFile(
            remotePath: path,
            size: size,
            lastModified: Date(timeIntervalSince1970: mtime)
        )
    }

    private func metadata(
        title: String? = nil,
        durationMs: Int? = nil,
        sampleRate: Int? = nil
    ) -> AudioMetadata {
        AudioMetadata(
            title: title,
            artist: nil,
            album: nil,
            albumArtist: nil,
            genre: nil,
            trackNumber: nil,
            discNumber: nil,
            year: nil,
            durationMs: durationMs,
            sampleRate: sampleRate,
            bitDepth: nil,
            channels: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false
        )
    }

    @Test("增量落库：insert / update / delete；列值与 path 语义")
    func appliesSMBPlanToDatabase() throws {
        let (manager, _) = try makeManager()
        let server = makeServer()
        let serverID = server.id.uuidString
        let base = try #require(SMBIdentity.baseURL(for: server))
        let host = WebDAVCacheLayout.hostComponent(baseURL: base)
        let remote = "Music/music/a.mp3"
        let file = remoteFile(remote, size: 123)

        let report = try manager.applySMBLibraryChanges(
            serverID: serverID,
            hostComponent: host,
            changes: [.insert(file)]
        )
        #expect(report.inserted == 1)
        let rows = try manager.smbLibraryRows(serverID: serverID)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.stableId == SMBIdentity.stableID(baseURL: base, remotePath: remote))
        #expect(row.isSMB)
        #expect(row.isNetworkLibrary)
        #expect(!row.isWebDAV)
        #expect(row.smbServerId == serverID)
        #expect(row.webdavServerId == nil)
        #expect(row.remotePath == remote)
        #expect(row.path == remote)
        #expect(row.title == "a")
        #expect(row.fileSize == 123)
        #expect(row.durationMs == nil)
        #expect(row.modificationDate == 1_700_000_000_000_000)
        // 其他服务器的行不会混入
        #expect(try manager.smbLibraryRows(serverID: UUID().uuidString).isEmpty)

        let updated = remoteFile(remote, size: 456)
        let report2 = try manager.applySMBLibraryChanges(
            serverID: serverID,
            hostComponent: host,
            changes: [.update(updated, stableId: row.stableId)]
        )
        #expect(report2.updated == 1)
        #expect(try manager.getTrack(byStableId: row.stableId)?.fileSize == 456)

        try manager.addToFavorites(trackStableId: row.stableId)
        let playlist = try manager.createPlaylist(title: "P1")
        let playlistId = try #require(playlist.id)
        try manager.addToPlaylist(playlistId: playlistId, trackStableId: row.stableId)

        let report3 = try manager.applySMBLibraryChanges(
            serverID: serverID,
            hostComponent: host,
            changes: [.delete(stableId: row.stableId, remotePath: remote)]
        )
        #expect(report3.deleted == 1)
        #expect(try manager.getTrack(byStableId: row.stableId) == nil)
        #expect(try manager.isFavorite(trackStableId: row.stableId) == false)
        #expect(try manager.getPlaylistItems(playlistId: playlistId).isEmpty)
    }

    @Test("removeSMBLibraryRows：删行与引用，不碰别的服务器")
    func removeRowsCleansReferences() throws {
        let (manager, _) = try makeManager()
        let server = makeServer()
        let base = try #require(SMBIdentity.baseURL(for: server))
        let host = WebDAVCacheLayout.hostComponent(baseURL: base)
        let a = remoteFile("Music/music/a.mp3", size: 1)
        let b = remoteFile("Music/music/b.flac", size: 2)
        try manager.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: host,
            changes: [.insert(a), .insert(b)]
        )
        let rows = try manager.smbLibraryRows(serverID: server.id.uuidString)
        #expect(rows.count == 2)
        try manager.addToFavorites(trackStableId: rows[0].stableId)
        let removed = try manager.removeSMBLibraryRows(serverID: server.id.uuidString)
        #expect(removed == 2)
        #expect(try manager.smbLibraryRows(serverID: server.id.uuidString).isEmpty)
        #expect(try manager.isFavorite(trackStableId: rows[0].stableId) == false)
    }

    @Test("元数据回填通用化：SMB 行生效、WebDAV 行为不变、本地行返回 nil")
    func backfillNetworkMetadata() throws {
        let (manager, _) = try makeManager()
        let server = makeServer()
        let base = try #require(SMBIdentity.baseURL(for: server))
        let host = WebDAVCacheLayout.hostComponent(baseURL: base)
        let remote = "Music/music/a.mp3"
        try manager.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: host,
            changes: [.insert(remoteFile(remote, size: 10))]
        )
        let smbId = SMBIdentity.stableID(baseURL: base, remotePath: remote)

        let first = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(title: "Real Song", durationMs: 123_456, sampleRate: 44_100),
            fileChanged: false
        ))
        #expect(first.title == "Real Song")
        #expect(first.durationMs == 123_456)
        #expect(first.sampleRate == 44_100)

        // 文件未变且 title 已不是文件名派生 → 不覆盖
        let second = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(title: "Scraped", durationMs: 999),
            fileChanged: false
        ))
        #expect(second.title == "Real Song")
        #expect(second.durationMs == 123_456)

        // 文件变更 → title / duration 更新
        let third = try #require(try manager.backfillNetworkTrackMetadata(
            stableId: smbId,
            metadata: metadata(title: "Scraped", durationMs: 999),
            fileChanged: true
        ))
        #expect(third.title == "Scraped")
        #expect(third.durationMs == 999)

        // 旧公共 API 兼容：WebDAV 行仍可走 backfillWebDAVTrackMetadata
        let webdavRemote = "music/w.mp3"
        try manager.applyWebDAVLibraryChanges(
            serverID: UUID().uuidString,
            hostComponent: "nas.local-8081",
            changes: [.insert(WebDAVLibraryRemoteFile(
                remotePath: webdavRemote,
                size: 5,
                lastModified: Date(timeIntervalSince1970: 1_700_000_000)
            ))]
        )
        let webdavId = WebDAVLibraryIdentity.stableID(hostComponent: "nas.local-8081", remotePath: webdavRemote)
        let webdav = try #require(try manager.backfillWebDAVTrackMetadata(
            stableId: webdavId,
            metadata: metadata(title: "W", durationMs: 10),
            fileChanged: false
        ))
        #expect(webdav.title == "W")
        #expect(webdav.durationMs == 10)

        // 本地行不参与网络回填
        var local = webdav
        local.id = nil
        local.stableId = "local-1"
        local.source = TrackSource.local.rawValue
        local.webdavServerId = nil
        local.smbServerId = nil
        local.remotePath = nil
        local.path = "local.mp3"
        try manager.upsertTrack(local)
        #expect(try manager.backfillNetworkTrackMetadata(
            stableId: "local-1",
            metadata: metadata(title: "L", durationMs: 5),
            fileChanged: true
        ) == nil)
    }

    @Test("同步排除：SMB 行 isNetworkTrack true；同步三处形状守卫")
    func syncExclusionGuard() throws {
        let (manager, queue) = try makeManager()
        let server = makeServer()
        let base = try #require(SMBIdentity.baseURL(for: server))
        let host = WebDAVCacheLayout.hostComponent(baseURL: base)
        let remote = "Music/music/a.mp3"
        try manager.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: host,
            changes: [.insert(remoteFile(remote, size: 1))]
        )
        let smbId = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        let flag = try queue.read { db in
            try SyncContentHashResolver.isNetworkTrack(db, stableId: smbId)
        }
        let unknown = try queue.read { db in
            try SyncContentHashResolver.isNetworkTrack(db, stableId: "not-a-track")
        }
        #expect(flag)
        #expect(!unknown)

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let markers: [(String, String)] = [
            ("TingFi/Sync/SyncChangeLogMapper.swift", "isNetworkTrack"),
            ("TingFi/Services/SyncChangeLogDanglingRepair.swift", "isNetworkTrack"),
            ("TingFi/Services/DatabaseSyncCollectionFacts.swift", "isSyncable"),
            ("TingFi/Services/DatabaseSyncPeerLibraryFacts.swift", "isSyncable"),
            ("TingFi/Services/DatabaseManager+ContentHash.swift", "isSyncable"),
        ]
        for (relative, marker) in markers {
            let source = try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
            #expect(source.contains(marker), "missing network-track sync guard in \(relative)")
        }
    }
}

// MARK: - 扫描器（mock）

private actor SMBMockLibraryLister: SMBLibraryListing {
    var tree: [String: [SMBEntry]]
    var listCounter = 0
    var visitedPaths: [String] = []

    init(tree: [String: [SMBEntry]]) {
        self.tree = tree
    }

    func list(path: String) async throws -> [SMBEntry] {
        listCounter += 1
        visitedPaths.append(path)
        if path == "boom" { throw SMBError.connectionFailed }
        return tree[path] ?? []
    }

    func setTree(_ tree: [String: [SMBEntry]]) {
        self.tree = tree
    }

    func count() -> Int { listCounter }
}

struct SMBLibraryIndexerTests {
    private func makeManager() throws -> DatabaseManager {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        return manager
    }

    private func entry(
        _ name: String,
        directory: Bool = false,
        size: Int64? = nil,
        modified: TimeInterval = 1_700_000_000
    ) -> SMBEntry {
        SMBEntry(
            name: name,
            isDirectory: directory,
            size: size,
            modifiedDate: Date(timeIntervalSince1970: modified)
        )
    }

    private func makeServer(root: String) -> SMBServer {
        SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: "Music",
            username: "u",
            rootPath: root
        )
    }

    @Test("递归扫描：只收根内音频；带 share 前缀；第二次零变更；远端删除清理")
    func scansRecursivelyAndIncrementally() async throws {
        let manager = try makeManager()
        let server = makeServer(root: "music")
        let tree: [String: [SMBEntry]] = [
            "music": [
                entry("rock", directory: true),
                entry("a.mp3", size: 10),
                entry("cover.jpg", size: 5),
            ],
            "music/rock": [
                entry("b.flac", size: 20),
                entry("readme.txt", size: 1),
            ],
        ]
        let lister = SMBMockLibraryLister(tree: tree)
        let indexer = SMBLibraryIndexer(server: server, client: lister, database: manager)
        let first = try await indexer.scan()
        #expect(first.directoriesVisited == 2)
        #expect(first.filesFound == 2)
        #expect(first.inserted == 2)
        let rows = try manager.smbLibraryRows(serverID: server.id.uuidString)
        #expect(Set(rows.compactMap(\.remotePath)) == ["Music/music/a.mp3", "Music/music/rock/b.flac"])
        #expect(rows.allSatisfy { $0.isSMB })
        #expect(rows.allSatisfy { $0.smbServerId == server.id.uuidString })
        #expect(rows.allSatisfy { $0.path == $0.remotePath })

        let second = try await indexer.scan()
        #expect(second.inserted == 0)
        #expect(second.updated == 0)
        #expect(second.deleted == 0)

        await lister.setTree([
            "music": [
                entry("rock", directory: true),
                entry("a.mp3", size: 10),
            ],
            "music/rock": [],
        ])
        let third = try await indexer.scan()
        #expect(third.deleted == 1)
        #expect(try manager.smbLibraryRows(serverID: server.id.uuidString).count == 1)
        #expect(try manager.webDAVLibraryRows(serverID: server.id.uuidString).isEmpty)
    }

    @Test("空 rootPath → 不访问网络、不改库")
    func skipsWhenRootPathEmpty() async throws {
        let manager = try makeManager()
        let server = makeServer(root: "")
        let lister = SMBMockLibraryLister(tree: [:])
        let indexer = SMBLibraryIndexer(server: server, client: lister, database: manager)
        let summary = try await indexer.scan()
        #expect(summary == SMBLibraryScanSummary())
        #expect(await lister.count() == 0)
    }

    @Test("扫描失败不留半套库；取消原样透传")
    func failureLeavesLibraryUntouchedAndCancellationPropagates() async throws {
        let manager = try makeManager()
        let server = makeServer(root: "boom")
        let lister = SMBMockLibraryLister(tree: ["boom": [entry("a.mp3", size: 1)]])
        let indexer = SMBLibraryIndexer(server: server, client: lister, database: manager)
        await #expect(throws: SMBError.connectionFailed) {
            _ = try await indexer.scan()
        }
        #expect(try manager.smbLibraryRows(serverID: server.id.uuidString).isEmpty)

        let okServer = makeServer(root: "music")
        let okLister = SMBMockLibraryLister(tree: ["music": [entry("a.mp3", size: 1)]])
        let okIndexer = SMBLibraryIndexer(server: okServer, client: okLister, database: manager)
        let task = Task { try await okIndexer.scan() }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(try manager.smbLibraryRows(serverID: okServer.id.uuidString).isEmpty)
    }
}

// MARK: - 播放解析（SMB 缓存命中 / mock 下载）

private actor SMBMockFileDownloader: SMBFileDownloading {
    let payload: Data
    let failure: SMBError?
    private(set) var paths: [String] = []

    init(payload: Data = Data([1, 2, 3, 4, 5]), failure: SMBError? = nil) {
        self.payload = payload
        self.failure = failure
    }

    func download(
        remotePath: String,
        to localURL: URL,
        progress: (@Sendable (Int64, Int64) -> Bool)?
    ) async throws {
        paths.append(remotePath)
        if let failure { throw failure }
        try payload.write(to: localURL)
        _ = progress?(Int64(payload.count), Int64(payload.count))
    }

    func recordedPaths() -> [String] { paths }
}

struct SMBTrackLocatorTests {
    private func makeSetup() throws -> (DatabaseManager, SMBServer, URL, SMBPlaybackEnvironment, SMBMockFileDownloader) {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        let server = SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: "Music",
            username: "u",
            rootPath: "music"
        )
        let base = try #require(SMBIdentity.baseURL(for: server))
        try manager.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: WebDAVCacheLayout.hostComponent(baseURL: base),
            changes: [.insert(WebDAVLibraryRemoteFile(
                remotePath: "Music/music/a.mp3",
                size: 5,
                lastModified: Date(timeIntervalSince1970: 1_700_000_000)
            ))]
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-smb-test-\(UUID().uuidString)", isDirectory: true)
        let cache = WebDAVCacheStore(rootURL: root)
        let downloader = SMBMockFileDownloader()
        let env = SMBPlaybackEnvironment(
            settings: SMBSettings(servers: [server]),
            cache: cache,
            cacheLimitBytes: 1_000_000,
            offlineRetain: false,
            makeDownloader: { _, _ in downloader }
        )
        return (manager, server, root, env, downloader)
    }

    @Test("live() 共享同一 cache 与 gate 实例；缓存根为 SMB 目录")
    func liveEnvironmentSharesCacheAndGate() {
        let first = SMBPlaybackEnvironment.live()
        let second = SMBPlaybackEnvironment.live()
        #expect(first.cache === second.cache)
        #expect(first.gate === second.gate)
        #expect(first.gate === WebDAVPlaybackEnvironment.sharedGate)
        #expect(first.cache.rootURL == WebDAVCacheStore.smbDefaultRootURL())
    }

    @Test("缓存未命中 → nil（不下载）；ensurePlayableTrack 用 mock 下载后命中")
    func cacheMissThenDownloadAndHit() async throws {
        let (manager, server, root, env, downloader) = try makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try #require(SMBIdentity.baseURL(for: server))
        let remote = "Music/music/a.mp3"
        let stableId = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        let track = try #require(try manager.getTrack(byStableId: stableId))
        #expect(track.isSMB)
        #expect(track.path == remote)

        // 未命中：辅助路径 / cachedLocalURL 都 nil，且不触发下载
        #expect(SMBTrackLocator.auxiliaryLocalURL(for: track, environment: env) == nil)
        let miss = await SMBTrackLocator.cachedLocalURL(for: track, environment: env)
        #expect(miss == nil)
        #expect(await downloader.recordedPaths().isEmpty)

        // 未命中 → 下载到缓存；传给 SMBClient 的是共享根相对路径
        let playable = try await SMBTrackLocator.ensurePlayableTrack(
            track,
            environment: env,
            database: manager
        )
        let expectedURL = WebDAVCacheLayout.fileURL(root: root, baseURL: base, remotePath: remote)
        #expect(URL(fileURLWithPath: playable.path).standardizedFileURL == expectedURL.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: expectedURL.path))
        #expect(await downloader.recordedPaths() == ["music/a.mp3"])

        // 命中：辅助路径 / cachedLocalURL 返回缓存 URL；热路径（durationMs 非空）不再解析
        var hot = track
        hot.durationMs = 12_345
        #expect(SMBTrackLocator.auxiliaryLocalURL(for: hot, environment: env)?.standardizedFileURL
            == expectedURL.standardizedFileURL)
        let hit = await SMBTrackLocator.cachedLocalURL(for: hot, environment: env)
        #expect(hit?.standardizedFileURL == expectedURL.standardizedFileURL)
        let hotPlayable = try await SMBTrackLocator.ensurePlayableTrack(hot, environment: env, database: manager)
        #expect(hotPlayable.durationMs == 12_345)
        #expect(hotPlayable.path == expectedURL.path)
        #expect(await downloader.recordedPaths() == ["music/a.mp3"])
    }

    @Test("服务器缺失 / id 非法 → invalidTrack 文案 key；下载取消 → cancelled")
    func invalidTrackAndCancellation() async throws {
        let (manager, server, root, env, _) = try makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try #require(SMBIdentity.baseURL(for: server))
        let remote = "Music/music/a.mp3"
        let track = try #require(try manager.getTrack(
            byStableId: SMBIdentity.stableID(baseURL: base, remotePath: remote)
        ))
        var invalid = track
        invalid.smbServerId = UUID().uuidString
        let resolution = await SMBTrackLocator.resolveForPlayer(
            invalid,
            environment: env,
            database: manager
        )
        #expect(resolution.failureKey == "smb_error_invalid_track")
        #expect(!resolution.cancelled)
        #expect(resolution.track.stableId == track.stableId)

        var badUUID = track
        badUUID.smbServerId = "not-a-uuid"
        let badResolution = await SMBTrackLocator.resolveForPlayer(
            badUUID,
            environment: env,
            database: manager
        )
        #expect(badResolution.failureKey == "smb_error_invalid_track")

        let cancelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-smb-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cancelRoot) }
        let cancelEnv = SMBPlaybackEnvironment(
            settings: SMBSettings(servers: [server]),
            cache: WebDAVCacheStore(rootURL: cancelRoot),
            makeDownloader: { _, _ in SMBMockFileDownloader(failure: .cancelled) }
        )
        let cancelled = await SMBTrackLocator.resolveForPlayer(
            track,
            environment: cancelEnv,
            database: manager
        )
        #expect(cancelled.cancelled)
        #expect(cancelled.failureKey == nil)
    }
}


// MARK: - 浏览页队列 Track 的播放解析（SMB-5：未缓存曲目切歌自动下载）

struct SMBBrowseQueueResolutionTests {
    private func makeSetup() throws
        -> (DatabaseManager, SMBServer, URL, SMBPlaybackEnvironment, SMBMockFileDownloader, WebDAVCacheStore) {
        let database = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: database)
        try manager.createTables()
        let server = SMBServer(
            displayName: "NAS",
            host: "nas.local",
            port: 445,
            share: "Music",
            username: "u",
            rootPath: "music"
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-smb-queue-\(UUID().uuidString)", isDirectory: true)
        let cache = WebDAVCacheStore(rootURL: root)
        let downloader = SMBMockFileDownloader()
        let env = SMBPlaybackEnvironment(
            settings: SMBSettings(servers: [server]),
            cache: cache,
            cacheLimitBytes: 1_000_000,
            offlineRetain: false,
            makeDownloader: { _, _ in downloader }
        )
        return (manager, server, root, env, downloader, cache)
    }

    private func makeQueue(
        server: SMBServer,
        base: URL,
        cache: WebDAVCacheStore
    ) -> [Track] {
        SMBBrowserQueue.queueTracks(
            entries: [
                SMBEntry(name: "01.flac", isDirectory: false, size: 3, modifiedDate: nil),
                SMBEntry(name: "Subalbum", isDirectory: true, size: nil, modifiedDate: nil),
                SMBEntry(name: "02.mp3", isDirectory: false, size: 3, modifiedDate: nil),
            ],
            server: server,
            directory: "music",
            baseURL: base,
            cacheRoot: cache.rootURL
        )
    }

    @Test("队列 Track 缓存命中：resolveForPlayer 直接返回缓存 URL，不触发下载；DB 无行也容忍")
    func cachedQueueTrackResolvesWithoutDownload() async throws {
        let (manager, server, root, env, downloader, cache) = try makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try #require(SMBIdentity.baseURL(for: server))
        let queue = makeQueue(server: server, base: base, cache: cache)
        #expect(queue.count == 2)
        let track = queue[0]
        let remote = try #require(track.remotePath)
        let (part, final) = try await cache.prepare(baseURL: base, remotePath: remote)
        try Data([1, 2, 3]).write(to: part)
        try await cache.commit(
            part: part,
            final: final,
            relativePath: WebDAVCacheLayout.relativePath(baseURL: base, remotePath: remote),
            size: 3,
            offlineRetained: false
        )

        let resolution = await SMBTrackLocator.resolveForPlayer(track, environment: env, database: manager)
        #expect(!resolution.cancelled)
        #expect(resolution.failureKey == nil)
        #expect(URL(fileURLWithPath: resolution.track.path).standardizedFileURL == final.standardizedFileURL)
        #expect(await downloader.recordedPaths().isEmpty)
    }

    @Test("队列 Track 未缓存：ensurePlayableTrack 用 mock 下载器落缓存并返回本地 URL（不依赖入库行）")
    func uncachedQueueTrackDownloadsOnDemand() async throws {
        let (manager, server, root, env, downloader, cache) = try makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try #require(SMBIdentity.baseURL(for: server))
        let queue = makeQueue(server: server, base: base, cache: cache)
        let track = queue[1]
        let remote = try #require(track.remotePath)
        // 队列 Track 不在曲库里：DB 无行也必须能解析播放
        let row = try manager.getTrack(byStableId: track.stableId)
        #expect(row == nil)
        #expect(await downloader.recordedPaths().isEmpty)

        let playable = try await SMBTrackLocator.ensurePlayableTrack(track, environment: env, database: manager)
        let expected = WebDAVCacheLayout.fileURL(root: root, baseURL: base, remotePath: remote)
        #expect(URL(fileURLWithPath: playable.path).standardizedFileURL == expected.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: expected.path))
        #expect(await downloader.recordedPaths() == ["music/02.mp3"])
        #expect(playable.isSMB)
        #expect(playable.stableId == track.stableId)
    }
}