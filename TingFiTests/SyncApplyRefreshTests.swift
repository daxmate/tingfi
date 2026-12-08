//
//  SyncApplyRefreshTests.swift
//  TingFiTests
//
//  P07（审计 2026-12-08）：局域网同步 apply 成功后 → 界面刷新广播。
//  - apply 有行落库 → 去抖后三个通知各一次（library / playlists / favorites）
//  - apply 0 行（全部跳过 / delete 被忽略）→ 不广播
//  - 去抖窗口内两次 apply → 只广播一轮
//  - 生产 scheduler（真实 Task.sleep）确实会把广播发出来
//
//  夹具走 DatabaseManager.init(dbWriter:) + createTables()（内存库真实路径，与
//  SyncLWWReconcileTests 同款）。调度用手动时钟：不依赖真实定时器，也不拖慢用例。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

/// 手动时钟：只记录排定的动作，由用例显式触发（同步、可控）。
@MainActor
private final class ManualRefreshClock: SyncApplyRefreshScheduling {
    @MainActor
    private final class ScheduledTask: SyncApplyRefreshScheduled {
        let action: @MainActor () -> Void
        private(set) var isCancelled = false

        init(action: @escaping @MainActor () -> Void) {
            self.action = action
        }

        func cancel() {
            isCancelled = true
        }
    }

    private var tasks: [ScheduledTask] = []
    private(set) var scheduledCount = 0
    var cancelledCount: Int { tasks.filter(\.isCancelled).count }

    func schedule(
        after _: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any SyncApplyRefreshScheduled {
        scheduledCount += 1
        let task = ScheduledTask(action: action)
        tasks.append(task)
        return task
    }

    /// 模拟「去抖到点」：只执行未被取消的任务。
    func fire() {
        for task in tasks where !task.isCancelled {
            task.action()
        }
    }
}

/// 广播记录器（只在主 actor 上读写，故不需要额外同步）。
private final class PostRecorder {
    private(set) var names: [Notification.Name] = []

    func record(_ name: Notification.Name) {
        names.append(name)
    }
}

@Suite("SyncApplyRefresh · 同步到达广播（P07）")
@MainActor
struct SyncApplyRefreshTests {
    // MARK: - 夹具

    /// nonisolated：GRDB 的 write 闭包是同步非隔离的；在 @MainActor case 里内联写库
    /// 会被推断成 async 重载（编译器要求 await）——整段下沉到 nonisolated 方法里。
    nonisolated private static func insertTrack(into dbQueue: DatabaseQueue, stableId: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO track (stable_id, title, path) VALUES (?, ?, ?)",
                arguments: [stableId, "T-\(stableId)", "/m/\(stableId).flac"]
            )
        }
    }

    private static func favoriteRow(trackStableId: String) throws -> SyncChangeLogRow {
        SyncChangeLogRow(
            entity: .favorite, rowKey: trackStableId, op: .upsert, updatedAtMs: 10,
            payloadJSON: try SyncSnapshotCodec.encode(
                SyncFavoriteSnapshot(trackStableId: trackStableId)
            )
        )
    }

    private static func playlistRow(slug: String) throws -> SyncChangeLogRow {
        SyncChangeLogRow(
            entity: .playlist, rowKey: slug, op: .upsert, updatedAtMs: 10,
            payloadJSON: try SyncSnapshotCodec.encode(
                SyncPlaylistSnapshot(
                    slug: slug, title: "Mix", createdAt: 1, updatedAt: 10, lastPlayedAt: 0
                )
            )
        )
    }

    /// 等 applier 的「hop 主线程」Task 跑完（让出主 actor 一帧即可，不用真实去抖时长）。
    private static func settle() async {
        for _ in 0 ..< 3 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    /// 组装「手动时钟 + 记录器 + 注入 seam 的 applier」。
    private static func makeFixture(
        _ manager: DatabaseManager
    ) -> (applier: SyncChangeLogApplier, clock: ManualRefreshClock, recorder: PostRecorder) {
        let clock = ManualRefreshClock()
        let recorder = PostRecorder()
        let broadcaster = SyncApplyRefreshBroadcaster(
            scheduler: clock,
            post: { recorder.record($0) }
        )
        var applier = SyncChangeLogApplier(database: manager)
        applier.refreshRequester = {
            Task { @MainActor in broadcaster.scheduleRefresh() }
        }
        return (applier, clock, recorder)
    }

    // MARK: - 用例

    @Test("apply 一条 favorite + 一条 playlist → 去抖后三个通知各一次")
    func broadcastsThreeNotificationsOnce() async throws {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()
        try Self.insertTrack(into: dbQueue, stableId: "t1")

        let fixture = Self.makeFixture(manager)
        let applied = try fixture.applier.apply([
            try Self.favoriteRow(trackStableId: "t1"),
            try Self.playlistRow(slug: "mix"),
        ])
        #expect(applied == 2)
        await Self.settle()

        #expect(fixture.clock.scheduledCount == 1)
        #expect(fixture.recorder.names.isEmpty) // 去抖未到点 → 还没发
        fixture.clock.fire()
        #expect(
            fixture.recorder.names == [
                .libraryNeedsRefresh, .playlistsChanged, .favoritesChanged,
            ]
        )
    }

    @Test("applied == 0（行被跳过 / delete 被忽略）→ 一次广播都不发")
    func zeroAppliedDoesNotBroadcast() async throws {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()

        let fixture = Self.makeFixture(manager)
        // 本地没有这首歌 → favorite 行跳过（0 应用）；delete 行入口即忽略（0 应用）
        let delete = SyncChangeLogRow(
            entity: .favorite, rowKey: "t1", op: .delete, updatedAtMs: 20, payloadJSON: nil
        )
        let applied = try fixture.applier.apply([
            try Self.favoriteRow(trackStableId: "ghost"),
            delete,
        ])
        #expect(applied == 0)
        await Self.settle()

        #expect(fixture.clock.scheduledCount == 0)
        fixture.clock.fire()
        #expect(fixture.recorder.names.isEmpty)
    }

    @Test("去抖窗口内两次 apply → 只广播一轮（第二次取消第一次的待发广播）")
    func debounceMergesTwoApplies() async throws {
        let dbQueue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: dbQueue)
        try manager.createTables()
        try Self.insertTrack(into: dbQueue, stableId: "t1")

        let fixture = Self.makeFixture(manager)
        #expect(try fixture.applier.apply([try Self.favoriteRow(trackStableId: "t1")]) == 1)
        await Self.settle()
        #expect(fixture.clock.scheduledCount == 1)

        #expect(try fixture.applier.apply([try Self.playlistRow(slug: "mix")]) == 1)
        await Self.settle()
        #expect(fixture.clock.scheduledCount == 2) // 第二次排定 = 取消并替换第一次

        fixture.clock.fire()
        #expect(fixture.clock.cancelledCount == 1)
        #expect(fixture.recorder.names.count == 3) // 只发一轮（三个事件）
        #expect(
            fixture.recorder.names == [
                .libraryNeedsRefresh, .playlistsChanged, .favoritesChanged,
            ]
        )
    }

    @Test("生产 scheduler（真实 Task.sleep）到点后把三个通知发出来")
    func productionSchedulerFires() async throws {
        let recorder = PostRecorder()
        let broadcaster = SyncApplyRefreshBroadcaster(
            debounceInterval: 0.01,
            post: { recorder.record($0) }
        )
        broadcaster.scheduleRefresh()

        // 轮询等待（最多 1.5s，健康路径 ~10ms 就返回），不写死长睡
        var waitedTicks = 0
        while recorder.names.isEmpty, waitedTicks < 150 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitedTicks += 1
        }
        #expect(
            recorder.names == [
                .libraryNeedsRefresh, .playlistsChanged, .favoritesChanged,
            ]
        )
    }
}
