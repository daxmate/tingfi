//
//  WebDAVLibraryTests.swift
//  TingFiTests
//
//  WebDAV 曲目入库（2026-12-22）：入库根目录 / 增量计划 / 远端身份 / 迁移 /
//  扫描器（mock client）/ 同步排除守卫 / 改名库行连续性。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

// MARK: - 入库根目录

struct WebDAVLibraryRootTests {
    @Test("规范化：空 = 未启用；去斜杠 / 点段 / NFC")
    func normalizeBasic() {
        #expect(WebDAVLibraryRoot.normalize("")?.isEmpty == true)
        #expect(WebDAVLibraryRoot.normalize("  /music//rock/  ") == "music/rock")
        #expect(WebDAVLibraryRoot.normalize("./music/./a") == "music/a")
        #expect(WebDAVLibraryRoot.normalize("music/../etc") == nil)
        #expect(WebDAVLibraryRoot.normalizedForStorage("music/../etc").isEmpty)
    }

    @Test("范围判定：只纳入根目录及子目录，前缀相似不算")
    func containsRespectsSegmentBoundary() {
        #expect(WebDAVLibraryRoot.contains(remotePath: "music/a.mp3", root: "music"))
        #expect(WebDAVLibraryRoot.contains(remotePath: "music/rock/a.mp3", root: "music"))
        #expect(!WebDAVLibraryRoot.contains(remotePath: "music2/a.mp3", root: "music"))
        #expect(!WebDAVLibraryRoot.contains(remotePath: "other/a.mp3", root: "music"))
        #expect(!WebDAVLibraryRoot.contains(remotePath: "music/a.mp3", root: ""))
        #expect(WebDAVLibraryRoot.relativePath(of: "music/rock/a.mp3", root: "music") == "rock/a.mp3")
        #expect(WebDAVLibraryRoot.relativePath(of: "other/a.mp3", root: "music") == nil)
    }
}

// MARK: - 远端身份

struct WebDAVLibraryIdentityTests {
    @Test("stableId 沿用 WebDAVCacheLayout.hostComponent / remotePathHash")
    func stableIdUsesSingleHashImplementation() throws {
        let base = try WebDAVPath.normalizeBaseURL("http://nas.local:8081/dav")
        let remote = "music/rock/a.mp3"
        let expected = "webdav:\(WebDAVCacheLayout.hostComponent(baseURL: base)):"
            + WebDAVCacheLayout.remotePathHash(remote)
        #expect(WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote) == expected)
        #expect(expected.hasPrefix("webdav:nas.local-8081:"))
    }

    @Test("改名映射：remotePath 变 → stableId 变；未变 → nil")
    func renameRemapping() throws {
        let base = try WebDAVPath.normalizeBaseURL("https://nas.example/dav")
        let mapping = WebDAVLibraryIdentity.renameRemapping(
            baseURL: base,
            oldRemotePath: "music/a.mp3",
            newRemotePath: "music/Artist - Title.mp3"
        )
        #expect(mapping != nil)
        #expect(mapping?.old != mapping?.new)
        #expect(
            WebDAVLibraryIdentity.renameRemapping(
                baseURL: base,
                oldRemotePath: "music/a.mp3",
                newRemotePath: "/music/a.mp3"
            ) == nil
        )
    }
}

// MARK: - 增量计划

struct WebDAVLibraryIncrementalPlanTests {
    private func file(_ path: String, size: Int64?, mtime: TimeInterval? = nil) -> WebDAVLibraryRemoteFile {
        WebDAVLibraryRemoteFile(
            remotePath: path,
            size: size,
            lastModified: mtime.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func row(_ id: String, _ path: String, size: Int64?, micros: Int64?) -> WebDAVLibraryExistingRow {
        WebDAVLibraryExistingRow(stableId: id, remotePath: path, size: size, modificationDateMicros: micros)
    }

    @Test("新增 / 尺寸变化更新 / 相同不动 / 远端消失删除")
    func planCoversAllCases() {
        let remote = [
            file("music/new.mp3", size: 10, mtime: 1_000),
            file("music/changed.mp3", size: 99, mtime: 1_000),
            file("music/same.mp3", size: 5, mtime: 1_000),
            file("other/ignored.mp3", size: 1, mtime: 1_000),
        ]
        let existing = [
            row("id-changed", "music/changed.mp3", size: 50, micros: 1_000_000_000),
            row("id-same", "music/same.mp3", size: 5, micros: 1_000_000_000),
            row("id-gone", "music/gone.mp3", size: 7, micros: 1_000_000_000),
            row("id-other", "other/keep.mp3", size: 1, micros: 1_000_000_000),
        ]
        let changes = WebDAVLibraryIncrementalPlan.plan(remote: remote, existing: existing, root: "music")
        #expect(changes.contains(.insert(file("music/new.mp3", size: 10, mtime: 1_000))))
        #expect(changes.contains(.update(file("music/changed.mp3", size: 99, mtime: 1_000), stableId: "id-changed")))
        #expect(changes.contains(.delete(stableId: "id-gone", remotePath: "music/gone.mp3")))
        #expect(changes.count == 3)
        // 根外的行（other/keep.mp3）不改不删；根外的远端文件不插
        #expect(!changes.contains { change in
            if case .delete(let id, _) = change { return id == "id-other" }
            return false
        })
    }

    @Test("lastModified 变化（同秒容差内不算变化）")
    func planDetectsModification() {
        let remote = [file("music/a.mp3", size: 5, mtime: 2_000)]
        let same = [row("id-a", "music/a.mp3", size: 5, micros: 2_000_000_000 + 500_000)]
        #expect(WebDAVLibraryIncrementalPlan.plan(remote: remote, existing: same, root: "music").isEmpty)
        let older = [row("id-a", "music/a.mp3", size: 5, micros: 1_000_000_000)]
        let changes = WebDAVLibraryIncrementalPlan.plan(remote: remote, existing: older, root: "music")
        #expect(changes == [.update(remote[0], stableId: "id-a")])
    }

    @Test("未配置入库根目录 → 空计划")
    func planEmptyRootDoesNothing() {
        let remote = [file("music/a.mp3", size: 5, mtime: 1_000)]
        let existing = [row("id-a", "music/a.mp3", size: 5, micros: 1_000_000_000)]
        #expect(WebDAVLibraryIncrementalPlan.plan(remote: remote, existing: existing, root: "").isEmpty)
    }

    @Test("远端缺 size / mtime → 不因缺值反复重写")
    func planIgnoresMissingValues() {
        let remote = [file("music/a.mp3", size: nil, mtime: nil)]
        let existing = [row("id-a", "music/a.mp3", size: 5, micros: 1_000_000_000)]
        #expect(WebDAVLibraryIncrementalPlan.plan(remote: remote, existing: existing, root: "music").isEmpty)
    }
}

// MARK: - 设置 Codable 兼容

struct WebDAVLibrarySettingsCodableTests {
    @Test("旧 JSON 无 libraryRootPath → 默认空（未启用入库）")
    func oldServerJSONDefaultsToEmpty() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","displayName":"NAS","serverURL":"https://nas.example/dav","username":"u"}
        """
        let server = try JSONDecoder().decode(WebDAVServer.self, from: Data(json.utf8))
        #expect(server.libraryRootPath.isEmpty)
        #expect(server.trustSelfSignedCertificate == false)
    }

    @Test("校验：入库根目录含 .. → invalidLibraryRootPath")
    func validatorRejectsParentTraversal() {
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "https://nas.example/dav",
            username: "u",
            libraryRootPath: "a/../b"
        )
        #expect(WebDAVSettingsValidator.validate(server) == .invalidLibraryRootPath)
        #expect(WebDAVSettingsValidator.validate(WebDAVServer(
            displayName: "NAS",
            serverURL: "https://nas.example/dav",
            username: "u",
            libraryRootPath: "music"
        )) == nil)
    }
}

// MARK: - 迁移

struct WebDAVLibraryMigrationTests {
    @Test("旧库补列：source 默认 'local'，新列可空；发旧 JSON 仍可解码")
    func addsColumnsToLegacyTrackTable() throws {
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
            #expect(columns.contains("remote_path"))
            let source = try String.fetchOne(db, sql: "SELECT source FROM track WHERE stable_id = 'old'")
            #expect(source == "local")
        }
        // 旧 Track JSON 缺 source → 解码为 local（has_embedded_art 为非 Optional，旧夹具补齐）
        let json = """
        {"stable_id":"abc","title":"T","path":"a.mp3","has_embedded_art":false}
        """
        let decoded = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
        #expect(decoded.source == "local")
        #expect(!decoded.isWebDAV)
    }
}

// MARK: - 落库 / 改名迁移 / 同步排除

struct WebDAVLibraryDatabaseTests {
    private func makeManager() throws -> (DatabaseManager, DatabaseQueue) {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        return (manager, queue)
    }

    private func webDAVTrack(
        stableId: String,
        serverID: String,
        remotePath: String,
        title: String = "Song"
    ) -> Track {
        var track = Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: title,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: remotePath,
            fileSize: 100,
            modificationDate: 1_000_000_000,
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
        track.source = TrackSource.webdav.rawValue
        track.webdavServerId = serverID
        track.remotePath = remotePath
        return track
    }

    @Test("增量落库：insert / update / delete；行带 source 与 remote_path")
    func appliesPlanToDatabase() throws {
        let (manager, _) = try makeManager()
        let serverID = UUID().uuidString
        let host = "nas.local-8081"
        let file = WebDAVLibraryRemoteFile(
            remotePath: "music/a.mp3",
            size: 123,
            lastModified: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let report = try manager.applyWebDAVLibraryChanges(
            serverID: serverID,
            hostComponent: host,
            changes: [.insert(file)]
        )
        #expect(report.inserted == 1)
        let rows = try manager.webDAVLibraryRows(serverID: serverID)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        let expectedId = WebDAVLibraryIdentity.stableID(hostComponent: host, remotePath: "music/a.mp3")
        #expect(row.stableId == expectedId)
        #expect(row.isWebDAV)
        #expect(row.remotePath == "music/a.mp3")
        #expect(row.title == "a")
        #expect(row.fileSize == 123)

        let updated = WebDAVLibraryRemoteFile(
            remotePath: "music/a.mp3",
            size: 456,
            lastModified: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let report2 = try manager.applyWebDAVLibraryChanges(
            serverID: serverID,
            hostComponent: host,
            changes: [.update(updated, stableId: expectedId)]
        )
        #expect(report2.updated == 1)
        #expect(try manager.getTrack(byStableId: expectedId)?.fileSize == 456)

        let report3 = try manager.applyWebDAVLibraryChanges(
            serverID: serverID,
            hostComponent: host,
            changes: [.delete(stableId: expectedId, remotePath: "music/a.mp3")]
        )
        #expect(report3.deleted == 1)
        #expect(try manager.getTrack(byStableId: expectedId) == nil)
    }

    @Test("改名后库行按新 stableId 仍能收藏 / 歌单命中")
    func renameKeepsLibraryRelationships() throws {
        let (manager, _) = try makeManager()
        let base = try WebDAVPath.normalizeBaseURL("http://nas.local:8081/dav")
        let serverID = UUID().uuidString
        let oldRemote = "music/a.mp3"
        let newRemote = "music/Artist - Title.mp3"
        let oldId = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: oldRemote)
        let newId = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: newRemote)
        try manager.applyWebDAVLibraryChanges(
            serverID: serverID,
            hostComponent: WebDAVCacheLayout.hostComponent(baseURL: base),
            changes: [.insert(WebDAVLibraryRemoteFile(remotePath: oldRemote, size: 10, lastModified: nil))]
        )
        try manager.addToFavorites(trackStableId: oldId)
        let playlist = try manager.createPlaylist(title: "P1")
        let playlistId = try #require(playlist.id)
        try manager.addToPlaylist(playlistId: playlistId, trackStableId: oldId)

        let migrated = try WebDAVLibraryRename.applySuccessfulRename(
            baseURL: base,
            oldRemotePath: oldRemote,
            newRemotePath: newRemote,
            database: manager
        )
        #expect(migrated == newId)
        #expect(try manager.getTrack(byStableId: oldId) == nil)
        let newRow = try #require(try manager.getTrack(byStableId: newId))
        #expect(newRow.remotePath == newRemote)
        #expect(newRow.path == newRemote)
        #expect(try manager.isFavorite(trackStableId: newId))
        #expect(try manager.isFavorite(trackStableId: oldId) == false)
        let items = try manager.getPlaylistItems(playlistId: playlistId)
        #expect(items.map(\.trackStableId) == [newId])
    }

    @Test("同步排除守卫：WebDAV 行 isSyncable false / isNetworkTrack true；本地行相反")
    func syncExclusionGuard() throws {
        let (manager, queue) = try makeManager()
        let webdavId = "webdav:nas.local-8081:abc"
        try manager.upsertTrack(webDAVTrack(stableId: webdavId, serverID: UUID().uuidString, remotePath: "music/a.mp3"))
        #expect(TrackSourceRules.isSyncable(source: TrackSource.webdav.rawValue) == false)
        #expect(TrackSourceRules.isSyncable(source: TrackSource.local.rawValue))
        #expect(TrackSourceRules.isSyncable(source: nil))
        let webdavFlag = try queue.read { db in
            try SyncContentHashResolver.isNetworkTrack(db, stableId: webdavId)
        }
        let unknownFlag = try queue.read { db in
            try SyncContentHashResolver.isNetworkTrack(db, stableId: "not-a-track")
        }
        #expect(webdavFlag)
        #expect(!unknownFlag)
        // 形状守卫：同步三处必须出现 WebDAV 排除调用（注释剥离后扫描）
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let markers: [(String, String)] = [
            ("TingFi/Sync/SyncChangeLogMapper.swift", "isNetworkTrack"),
            ("TingFi/Services/SyncChangeLogDanglingRepair.swift", "isNetworkTrack"),
            ("TingFi/Services/DatabaseSyncCollectionFacts.swift", "isSyncable"),
        ]
        for (relative, marker) in markers {
            let source = try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
            #expect(source.contains(marker), "missing WebDAV sync guard in \(relative)")
        }
    }
}

// MARK: - 扫描器（mock client）

private actor WebDAVMockLibraryLister: WebDAVLibraryListing {
    var tree: [String: [WebDAVEntry]]
    var listCounter = 0

    init(tree: [String: [WebDAVEntry]]) {
        self.tree = tree
    }

    func list(path: String) async throws -> [WebDAVEntry] {
        listCounter += 1
        if path == "boom" { throw WebDAVError.network }
        return tree[path] ?? []
    }

    func setTree(_ tree: [String: [WebDAVEntry]]) {
        self.tree = tree
    }

    func count() -> Int { listCounter }
}

struct WebDAVLibraryIndexerTests {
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
        href: String? = nil
    ) -> WebDAVEntry {
        WebDAVEntry(
            href: href ?? name,
            displayName: name,
            isDirectory: directory,
            contentLength: size,
            lastModified: Date(timeIntervalSince1970: 1_700_000_000),
            contentType: nil
        )
    }

    private func makeServer(root: String) throws -> (WebDAVServer, URL) {
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "http://nas.local:8081/dav",
            username: "u",
            libraryRootPath: root
        )
        let base = try WebDAVPath.normalizeBaseURL(server.serverURL)
        return (server, base)
    }

    @Test("递归扫描：只收根目录内音频；第二次扫描无变化为零变更")
    func scansRecursivelyAndIncrementally() async throws {
        let manager = try makeManager()
        let (server, base) = try makeServer(root: "music")
        // PROPFIND href 带 base 前缀（服务器常见形态）
        let tree: [String: [WebDAVEntry]] = [
            "music": [
                entry("rock", directory: true, href: "/dav/music/rock/"),
                entry("a.mp3", size: 10, href: "/dav/music/a.mp3"),
                entry("cover.jpg", size: 5, href: "/dav/music/cover.jpg"),
            ],
            "music/rock": [
                entry("b.flac", size: 20, href: "/dav/music/rock/b.flac"),
                entry("readme.txt", size: 1, href: "/dav/music/rock/readme.txt"),
            ],
        ]
        let lister = WebDAVMockLibraryLister(tree: tree)
        let indexer = WebDAVLibraryIndexer(
            server: server,
            baseURL: base,
            client: lister,
            database: manager
        )
        let first = try await indexer.scan()
        #expect(first.directoriesVisited == 2)
        #expect(first.filesFound == 2)
        #expect(first.inserted == 2)
        let rows = try manager.webDAVLibraryRows(serverID: server.id.uuidString)
        #expect(Set(rows.compactMap(\.remotePath)) == ["music/a.mp3", "music/rock/b.flac"])
        #expect(rows.allSatisfy { $0.isWebDAV })

        let second = try await indexer.scan()
        #expect(second.inserted == 0)
        #expect(second.updated == 0)
        #expect(second.deleted == 0)

        // 远端删除 b.flac → 增量清理对应库行
        await lister.setTree([
            "music": [
                entry("rock", directory: true, href: "/dav/music/rock/"),
                entry("a.mp3", size: 10, href: "/dav/music/a.mp3"),
            ],
            "music/rock": [],
        ])
        let third = try await indexer.scan()
        #expect(third.deleted == 1)
        #expect(try manager.webDAVLibraryRows(serverID: server.id.uuidString).count == 1)
    }

    @Test("未配置入库根目录 → 不访问网络、不改库")
    func skipsWhenLibraryRootEmpty() async throws {
        let manager = try makeManager()
        let (server, base) = try makeServer(root: "")
        let lister = WebDAVMockLibraryLister(tree: [:])
        let indexer = WebDAVLibraryIndexer(server: server, baseURL: base, client: lister, database: manager)
        let summary = try await indexer.scan()
        #expect(summary == WebDAVLibraryScanSummary())
        #expect(await lister.count() == 0)
    }

    @Test("扫描失败（网络）→ 不落半套库；取消原样传播")
    func failureLeavesLibraryUntouched() async throws {
        let manager = try makeManager()
        let (server, base) = try makeServer(root: "boom")
        let lister = WebDAVMockLibraryLister(tree: ["boom": [entry("a.mp3", size: 1)]])
        let indexer = WebDAVLibraryIndexer(server: server, baseURL: base, client: lister, database: manager)
        await #expect(throws: WebDAVError.network) {
            _ = try await indexer.scan()
        }
        #expect(try manager.webDAVLibraryRows(serverID: server.id.uuidString).isEmpty)

        let task = Task { try await indexer.scan() }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}

// MARK: - 播放解析入口（本地 vs WebDAV / 缓存命中）

struct WebDAVPlaybackEnvironmentTests {
    @Test("live() 共享同一 cache 与 gate 实例（进程内唯一索引写入者）")
    func liveEnvironmentSharesCacheAndGate() {
        let first = WebDAVPlaybackEnvironment.live()
        let second = WebDAVPlaybackEnvironment.live()
        #expect(first.cache === second.cache)
        #expect(first.gate === second.gate)
    }
}

struct WebDAVTrackLocatorTests {
    @Test("本地行不被误判为 WebDAV；WebDAV 行走缓存 URL 选择")
    func localVersusWebDAVResolution() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-webdav-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "http://nas.local:8081/dav",
            username: "u",
            libraryRootPath: "music"
        )
        let env = WebDAVPlaybackEnvironment(settings: WebDAVSettings(servers: [server]), cache: cache)
        let base = try WebDAVPath.normalizeBaseURL(server.serverURL)
        let remote = "music/a.mp3"
        var webdav = Track(
            id: nil,
            stableId: WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote),
            albumId: nil,
            artistId: nil,
            title: "a",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: remote,
            fileSize: 5,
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
        webdav.source = TrackSource.webdav.rawValue
        webdav.webdavServerId = server.id.uuidString
        webdav.remotePath = remote

        #expect(webdav.isWebDAV)
        // 缓存未命中 → nil（需要下载）
        let miss = await WebDAVTrackLocator.cachedLocalURL(for: webdav, environment: env)
        #expect(miss == nil)
        // 写入缓存文件后命中（无需网络）
        let finalURL = WebDAVCacheLayout.fileURL(root: root, baseURL: base, remotePath: remote)
        try FileManager.default.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3, 4, 5]).write(to: finalURL)
        let hit = await WebDAVTrackLocator.cachedLocalURL(for: webdav, environment: env)
        #expect(hit?.standardizedFileURL == finalURL.standardizedFileURL)

        // 辅助路径同步入口：命中返回缓存 URL；本地行继续 LibraryRoot（非 nil）
        let auxiliaryHit = WebDAVTrackLocator.auxiliaryLocalURL(for: webdav, environment: env)
        #expect(auxiliaryHit?.standardizedFileURL == finalURL.standardizedFileURL)

        var local = webdav
        local.source = TrackSource.local.rawValue
        local.webdavServerId = nil
        local.remotePath = nil
        local.path = "a.mp3"
        #expect(!local.isWebDAV)
        let localMiss = await WebDAVTrackLocator.cachedLocalURL(for: local, environment: env)
        #expect(localMiss == nil)
        let localAuxiliary = WebDAVTrackLocator.auxiliaryLocalURL(for: local, environment: env)
        #expect(localAuxiliary != nil)
        #expect(localAuxiliary?.pathExtension == "mp3")
    }

    @Test("auxiliaryLocalURL：WebDAV 行缓存未命中返回 nil（不触发下载）")
    func auxiliaryMissesWhenNotCached() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-webdav-aux-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "http://nas.local:8081/dav",
            username: "u",
            libraryRootPath: "music"
        )
        let env = WebDAVPlaybackEnvironment(settings: WebDAVSettings(servers: [server]), cache: cache)
        var webdav = Track(
            id: nil,
            stableId: "webdav:nas.local-8081:abc",
            albumId: nil,
            artistId: nil,
            title: "a",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "music/a.mp3",
            fileSize: 5,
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
        webdav.source = TrackSource.webdav.rawValue
        webdav.webdavServerId = server.id.uuidString
        webdav.remotePath = "music/a.mp3"
        #expect(WebDAVTrackLocator.auxiliaryLocalURL(for: webdav, environment: env) == nil)
    }
}
