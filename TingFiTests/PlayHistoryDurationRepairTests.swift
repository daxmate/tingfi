//
//  PlayHistoryDurationRepairTests.swift
//  TingFiTests
//
//  存量播放时长封顶（repairInflatedPlayHistoryDurationsIfNeeded）的回归：
//  - 纯函数：曲目时长缺失/非正不封顶；超过 ×1.1 才压到上限
//  - 库级：超限行压到上限、同事务写 sync_outbox、完成门置位、二次调用幂等
//  - 清洁路径：无超限行不写 outbox，完成门照样置位
//
//  夹具与 PlayHistoryCleanupTests 同款：内存 DatabaseQueue + DatabaseManager
//  测试缝 + createTables()，跑真实生产代码路径。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

struct PlayHistoryDurationRepairTests {
    // MARK: - Fixture

    private static func makeManager() throws -> (DatabaseManager, DatabaseQueue) {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()
        return (manager, dbQueue)
    }

    /// 每用例独立的 UserDefaults suite，避免并行用例共享完成门。
    private static func makeDefaults() throws -> UserDefaults {
        let suiteName = "PlayHistoryDurationRepairTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    /// 按播放时刻顺序读时长，便于断言各行走势。
    private static func durations(_ db: Database) throws -> [Int64] {
        try Int64.fetchAll(db, sql: "SELECT play_duration_ms FROM play_history ORDER BY played_at")
    }

    private static func playHistoryOutboxCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox WHERE entity = 'play_history'") ?? 0
    }

    // MARK: - 纯函数

    @Test("封顶纯函数：duration 缺失/非正 → nil；正数 ×1.1；未超限不变")
    func capPureFunction() {
        #expect(PlayHistoryDurationCap.cap(trackDurationMs: nil) == nil)
        #expect(PlayHistoryDurationCap.cap(trackDurationMs: 0) == nil)
        #expect(PlayHistoryDurationCap.cap(trackDurationMs: -1) == nil)
        #expect(PlayHistoryDurationCap.cap(trackDurationMs: 100_000) == 110_000)

        #expect(PlayHistoryDurationCap.clamped(currentMs: 110_000, trackDurationMs: 100_000) == nil)
        #expect(PlayHistoryDurationCap.clamped(currentMs: 110_001, trackDurationMs: 100_000) == 110_000)
        #expect(PlayHistoryDurationCap.clamped(currentMs: 50_000, trackDurationMs: nil) == nil)
    }

    // MARK: - 库级修复

    @Test("超限行封顶 + 同事务写 outbox + 完成门置位 + 二次调用幂等")
    func repairClampsInflatedRows() throws {
        let (manager, dbQueue) = try Self.makeManager()
        let defaults = try Self.makeDefaults()

        try dbQueue.write { db in
            try db.execute(sql: """
            INSERT INTO track (stable_id, title, path, duration_ms)
            VALUES ('a', 'A', '/m/a.flac', 300000)
            """)
            // 60s 未超限 / 400s 超限 / 330s 正好等于 cap / 孤儿行无对应曲目。
            try db.execute(sql: """
            INSERT INTO play_history (track_stable_id, played_at, play_duration_ms) VALUES
            ('a', 100, 60000),
            ('a', 200, 400000),
            ('a', 300, 330000),
            ('orphan', 400, 900000)
            """)
        }

        try manager.repairInflatedPlayHistoryDurationsIfNeeded(defaults: defaults)

        try dbQueue.read { db in
            let durations = try Self.durations(db)
            #expect(durations == [60_000, 330_000, 330_000, 900_000])

            let outboxRows = try Row.fetchAll(
                db,
                sql: "SELECT row_key, payload_json FROM sync_outbox WHERE entity = 'play_history'"
            )
            #expect(outboxRows.count == 1)
            let outbox = try #require(outboxRows.first)
            #expect(outbox["row_key"] as String == "a|200")
            let payload: String = outbox["payload_json"]
            let snapshot = try SyncSnapshotCodec.decode(SyncPlayHistorySnapshot.self, from: payload)
            #expect(snapshot.trackStableId == "a")
            #expect(snapshot.playedAt == 200)
            #expect(snapshot.playDurationMs == 330_000)
        }
        #expect(PlayHistoryDurationClampGate.isCompleted(defaults: defaults))

        // 完成门已置位：再次调用不查库、不写 outbox。
        try manager.repairInflatedPlayHistoryDurationsIfNeeded(defaults: defaults)
        try dbQueue.read { db in
            let durations = try Self.durations(db)
            #expect(durations == [60_000, 330_000, 330_000, 900_000])
            #expect(try Self.playHistoryOutboxCount(db) == 1)
        }
    }

    // MARK: - 清洁路径

    @Test("无超限行：不写 outbox，完成门照样置位")
    func cleanRunMarksGateWithoutOutbox() throws {
        let (manager, dbQueue) = try Self.makeManager()
        let defaults = try Self.makeDefaults()

        try dbQueue.write { db in
            try db.execute(sql: """
            INSERT INTO track (stable_id, title, path, duration_ms)
            VALUES ('b', 'B', '/m/b.flac', 200000)
            """)
            try db.execute(sql: """
            INSERT INTO play_history (track_stable_id, played_at, play_duration_ms)
            VALUES ('b', 100, 100000)
            """)
        }

        try manager.repairInflatedPlayHistoryDurationsIfNeeded(defaults: defaults)

        try dbQueue.read { db in
            let durations = try Self.durations(db)
            #expect(durations == [100_000])
            #expect(try Self.playHistoryOutboxCount(db) == 0)
        }
        #expect(PlayHistoryDurationClampGate.isCompleted(defaults: defaults))
    }
}
