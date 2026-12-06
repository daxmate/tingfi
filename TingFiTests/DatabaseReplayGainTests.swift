//
//  DatabaseReplayGainTests.swift
//  TingFiTests
//
//  覆盖率批次 A：DatabaseManager+ReplayGain（ReplayGain 后台补算的 SQL 语义）。
//
//  为什么需要：这一层没有可剥离的纯逻辑，全是 SQL —— 也正因如此，改错不会被
//  编译器发现，只会表现为「补算永远跑不完 / 反复重算 / 标了失败还在重试 /
//  专辑增益把曲目增益冲掉」。这里用 DatabaseManager(dbWriter:) + createTables()
//  在内存 GRDB 上跑真实生产路径（与 PlayHistoryCleanupTests 同款测试缝）。
//
//  每条用例就是一条「能挡住什么改动」的判据（见 @Test 文案）。
//
// target: ios-only
//
import Foundation
import GRDB
import Testing

@testable import TingFi

struct DatabaseReplayGainTests {
    // MARK: - Fixture

    private static func makeManager() throws -> (DatabaseManager, DatabaseQueue) {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()
        return (manager, dbQueue)
    }

    private static func insertAlbums(_ db: Database, ids: [Int64]) throws {
        for id in ids {
            try db.execute(
                sql: "INSERT INTO album (id, title) VALUES (?, ?)",
                arguments: [id, "Album \(id)"]
            )
        }
    }

    private static func insertTrack(
        _ db: Database,
        stableId: String,
        albumId: Int64? = nil,
        discNo: Int? = nil,
        trackNo: Int? = nil,
        trackGain: Double? = nil,
        albumGain: Double? = nil,
        albumAnalysisAt: Int? = nil,
        state: String? = nil
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO track
                (stable_id, album_id, disc_no, track_no, title, path,
                 replaygain_track_gain, replaygain_album_gain,
                 replaygain_album_analysis_at, replaygain_analysis_state)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [stableId, albumId, discNo, trackNo, stableId, "/m/\(stableId).flac",
                        trackGain, albumGain, albumAnalysisAt, state]
        )
    }

    private static func row(_ db: Database, _ stableId: String) throws -> Row {
        try #require(try Row.fetchOne(
            db,
            sql: "SELECT * FROM track WHERE stable_id = ?",
            arguments: [stableId]
        ))
    }

    // MARK: - 待补算查询

    @Test("待补算：只取缺 track gain 且非 failed 的曲目，按 id 升序并尊重 limit")
    func tracksNeedingAnalysisFiltersAndOrders() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertTrack(db, stableId: "a") // 缺数据 → 入选
            try Self.insertTrack(db, stableId: "b", trackGain: -3) // 已有 → 排除
            try Self.insertTrack(db, stableId: "c", state: "failed") // 失败 → 永不重试
            try Self.insertTrack(db, stableId: "d", state: "pending") // 在途 → 入选
        }

        // 挡的是：失败曲目无限重试（把 HAVING/过滤写丢）；或漏掉 pending 曲目。
        #expect(try manager.tracksNeedingReplayGainAnalysis(limit: 10).map(\.stableId) == ["a", "d"])
        #expect(try manager.tracksNeedingReplayGainAnalysis(limit: 1).map(\.stableId) == ["a"])
    }

    @Test("进度：已分析数只数有 track gain 的，分母是全部曲目")
    func progressCountsAnalyzedAndTotal() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertTrack(db, stableId: "a", trackGain: -1)
            try Self.insertTrack(db, stableId: "b")
            try Self.insertTrack(db, stableId: "c", albumGain: -2) // 只有专辑增益不算已分析
        }

        let progress = try manager.replayGainAnalysisProgress()
        // 挡的是：把 albumGain 误当已分析（进度虚高，缺数据的曲目永不被补）。
        #expect(progress.analyzed == 1)
        #expect(progress.total == 3)
    }

    // MARK: - 写回曲目结果

    @Test("写回曲目：COALESCE 保留已有增益，来源首次落库后不被改写")
    func recordTrackAnalysisPreservesExistingValues() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertTrack(db, stableId: "x")
        }

        try manager.recordReplayGainAnalysis(
            stableId: "x",
            gains: ReplayGainMath.Gains(trackGain: -6.5, trackPeak: 0.91),
            source: .tag
        )

        try dbQueue.read { db in
            let row = try Self.row(db, "x")
            #expect(row["replaygain_track_gain"] as Double? == -6.5)
            #expect(row["replaygain_track_peak"] as Double? == 0.91)
            #expect(row["replaygain_album_gain"] as Double? == nil)
            #expect(row["replaygain_source"] as String? == "tag")
            #expect(row["replaygain_analysis_state"] as String? == "done")
            #expect((row["replaygain_analyzed_at"] as Int?) ?? 0 > 0)
        }

        // 第二次（专辑补算）只带了 album gain。
        try manager.recordReplayGainAnalysis(
            stableId: "x",
            gains: ReplayGainMath.Gains(albumGain: -5.0, albumPeak: 0.8),
            source: .analyzed
        )

        try dbQueue.read { db in
            let row = try Self.row(db, "x")
            // 挡的是：后一次写回把先前的曲目增益清成 NULL（COALESCE 写成 = ？）。
            #expect(row["replaygain_track_gain"] as Double? == -6.5)
            #expect(row["replaygain_album_gain"] as Double? == -5.0)
            // 挡的是：来源在 tag / analyzed 之间漂移 → 反复判「需要重算」。
            #expect(row["replaygain_source"] as String? == "tag")
        }
    }

    @Test("写回曲目：stableId 不存在时不插入新行（纯 UPDATE 语义）")
    func recordTrackAnalysisNeverInserts() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertTrack(db, stableId: "x")
        }

        try manager.recordReplayGainAnalysis(
            stableId: "missing",
            gains: ReplayGainMath.Gains(trackGain: -1),
            source: .analyzed
        )

        try dbQueue.read { db in
            let trackCount = try Track.fetchCount(db)
            let gain = try Self.row(db, "x")["replaygain_track_gain"] as Double?
            // 挡的是：INSERT OR REPLACE 误写成插入 → 脏行进曲库。
            #expect(trackCount == 1)
            #expect(gain == nil)
        }
    }

    @Test("标记失败：只写状态与时间戳，不动已有增益")
    func markFailedKeepsGains() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertTrack(db, stableId: "x", trackGain: -2.0)
            try db.execute(sql: "UPDATE track SET replaygain_analyzed_at = 111 WHERE stable_id = 'x'")
        }

        try manager.markReplayGainAnalysisFailed(stableId: "x")

        try dbQueue.read { db in
            let row = try Self.row(db, "x")
            #expect(row["replaygain_analysis_state"] as String? == "failed")
            #expect(row["replaygain_track_gain"] as Double? == -2.0)
            #expect((row["replaygain_analyzed_at"] as Int?) ?? 0 > 111)
        }
        // 失败后不再进入待补算队列（否则每次启动都重算同一首）。
        #expect(try manager.tracksNeedingReplayGainAnalysis(limit: 10).isEmpty)
    }

    // MARK: - 专辑补算

    @Test("专辑入选：仅当全部曲目已有 track gain、且还没算过/没记过尝试时间")
    func albumIdsNeedingAnalysisHasThreeConditions() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertAlbums(db, ids: [1, 2, 3, 4])
            // 1：两张都缺 album gain，且没尝试过 → 入选
            try Self.insertTrack(db, stableId: "a1", albumId: 1, trackGain: -1)
            try Self.insertTrack(db, stableId: "a2", albumId: 1, trackGain: -2)
            // 2：有曲目缺 track gain → 排除（专辑增益得等全曲目分析完）
            try Self.insertTrack(db, stableId: "b1", albumId: 2, trackGain: -1)
            try Self.insertTrack(db, stableId: "b2", albumId: 2)
            // 3：album gain 已经齐 → 排除
            try Self.insertTrack(db, stableId: "c1", albumId: 3, trackGain: -1, albumGain: -3)
            // 4：已经尝试过（成功或失败都记时间戳）→ 排除
            try Self.insertTrack(db, stableId: "d1", albumId: 4, trackGain: -1, albumAnalysisAt: 123)
            // 无专辑归属 → 排除
            try Self.insertTrack(db, stableId: "e1", trackGain: -1)
        }

        // 挡的是：三条 HAVING 任一条写丢 → 空专辑/半成品专辑反复入选，补算永远跑不完。
        #expect(try manager.albumIdsNeedingReplayGainAnalysis(limit: 10) == [1])
        #expect(try manager.albumIdsNeedingReplayGainAnalysis(limit: 1) == [1])
    }

    @Test("专辑曲目：按 disc / track / id 稳定排序")
    func tracksForAlbumAreOrdered() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertAlbums(db, ids: [1])
            try Self.insertTrack(db, stableId: "t2", albumId: 1, discNo: 2, trackNo: 1)
            try Self.insertTrack(db, stableId: "t1", albumId: 1, discNo: 1, trackNo: 2)
            try Self.insertTrack(db, stableId: "t0", albumId: 1, discNo: 1, trackNo: 1)
        }

        // 挡的是：按主键/插入顺序取曲目 → 多碟专辑的聚合顺序随导入顺序漂移。
        #expect(try manager.tracksForAlbumReplayGain(albumId: 1).map(\.stableId) == ["t0", "t1", "t2"])
    }

    @Test("专辑写回：新分析值覆盖旧值；nil 不冲掉已有增益，并给全专辑打时间戳")
    func recordAlbumAnalysisWritesAllTracks() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertAlbums(db, ids: [1])
            try Self.insertTrack(db, stableId: "a1", albumId: 1, trackGain: -1, albumGain: -3.0)
            try Self.insertTrack(db, stableId: "a2", albumId: 1, trackGain: -2)
        }

        try manager.recordAlbumReplayGainAnalysis(
            albumId: 1,
            gains: ReplayGainMath.Gains(albumGain: -4.5, albumPeak: 0.95)
        )

        try dbQueue.read { db in
            let first = try Self.row(db, "a1")
            // 挡的是：COALESCE 顺序写反（新值被旧值压住）→ 重算永远改不动陈旧增益。
            #expect(first["replaygain_album_gain"] as Double? == -4.5)
            #expect((first["replaygain_album_analysis_at"] as Int?) ?? 0 > 0)

            let second = try Self.row(db, "a2")
            #expect(second["replaygain_album_gain"] as Double? == -4.5)
            #expect(second["replaygain_album_peak"] as Double? == 0.95)
            #expect((second["replaygain_album_analysis_at"] as Int?) ?? 0 > 0)
        }
        // 写回后不再入选（否则每次启动重复算同一张专辑）。
        #expect(try manager.albumIdsNeedingReplayGainAnalysis(limit: 10).isEmpty)

        // 再来一次「无数据」写回（全 nil）：已有增益必须原样保留。
        try manager.recordAlbumReplayGainAnalysis(albumId: 1, gains: ReplayGainMath.Gains())
        try dbQueue.read { db in
            let first = try Self.row(db, "a1")
            // 挡的是：nil 被当成 0 写回 → 专辑增益被清零，播放音量突变。
            #expect(first["replaygain_album_gain"] as Double? == -4.5)
            #expect(first["replaygain_album_peak"] as Double? == 0.95)
        }
    }

    @Test("专辑分析失败（gains = nil）：只记尝试时间戳，不写增益")
    func recordAlbumFailureOnlyStamps() throws {
        let (manager, dbQueue) = try Self.makeManager()
        try dbQueue.write { db in
            try Self.insertAlbums(db, ids: [2])
            try Self.insertTrack(db, stableId: "b1", albumId: 2, trackGain: -1)
            try Self.insertTrack(db, stableId: "b2", albumId: 2, trackGain: -2)
        }

        try manager.recordAlbumReplayGainAnalysis(albumId: 2, gains: nil)

        try dbQueue.read { db in
            for stableId in ["b1", "b2"] {
                let row = try Self.row(db, stableId)
                // 挡的是：失败也写增益（NaN/0 进播放链）或漏打时间戳（无限重试）。
                #expect(row["replaygain_album_gain"] as Double? == nil)
                #expect((row["replaygain_album_analysis_at"] as Int?) ?? 0 > 0)
            }
        }
        #expect(try manager.albumIdsNeedingReplayGainAnalysis(limit: 10).isEmpty)
    }

    // MARK: - 老库补列迁移

    @Test("老库补列：缺 ReplayGain 元数据列时补齐，重复执行幂等")
    func addAnalysisColumnsIsIdempotent() throws {
        let dbQueue = try DatabaseQueue()
        try dbQueue.write { db in
            try db.execute(sql: """
            CREATE TABLE track (
                id INTEGER PRIMARY KEY,
                stable_id TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                path TEXT NOT NULL
            )
            """)
            #expect(try db.columns(in: "track").count == 4)

            // 生产迁移与单测共用同一实现：老库首次补齐 4 列。
            try DatabaseManager.addTrackReplayGainAnalysisColumnsIfNeeded(db)
            let columns = try db.columns(in: "track").map(\.name)
            for name in [
                "replaygain_source", "replaygain_analysis_state",
                "replaygain_analyzed_at", "replaygain_album_analysis_at",
            ] {
                #expect(columns.contains(name), "缺列 \(name)")
            }
            #expect(columns.count == 8)

            // 第二次必须跳过（否则 ALTER TABLE 重复加列直接抛错，启动即失败）。
            try DatabaseManager.addTrackReplayGainAnalysisColumnsIfNeeded(db)
            #expect(try db.columns(in: "track").count == 8)
        }
    }
}
