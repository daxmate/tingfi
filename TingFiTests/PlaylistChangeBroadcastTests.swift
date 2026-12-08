//
//  PlaylistChangeBroadcastTests.swift
//  TingFiTests
//
//  批 1（2026-12-08）新增行覆盖率补齐：歌单写入口统一广播 .playlistsChanged。
//
//  覆盖对象（CI diff 覆盖率红项 = 46 行新增可执行行）：
//    · AppCoordinator+ImportExport.swift（33 行）：批量语义（post / begin / end /
//      perform）+ 8 个写入口各自的单次广播；
//    · AppCoordinator+M3U.swift（11 行）：「一次导入 = 一批写」的包装块；
//    · AppCoordinator.swift（2 行）：playlistMutationDepth / playlistMutationDirty。
//
//  三段设计：
//    A 纯通知语义（不写库）：批外 / 批内 / 空批 / 嵌套 / 抛错后 depth 归零；
//    B 写入口集成（真 DatabaseManager.shared，测试宿主库）：每个入口恰好 1 次广播；
//    C M3U 导入（真导入路径）：整批只广播 1 次、新行全部执行。
//
//  共享 DB 说明：AppCoordinator / DatabaseManager 都是 `static let` 单例，没有注入缝，
//  B/C 只能用测试宿主自己的库。所有写操作带 `codex-cov-` + UUID 前缀，结束时**只删
//  本测试创建的歌单 / 曲目**（不整库清理），套件 .serialized 让 B/C 对共享库串行。
//
//  通知观察：`addObserver(queue: nil)` 在 post 线程同步回调 → 断言前计数已就绪，
//  不用 sleep 轮询（也就没有线程饥饿导致的假红）。
//

import Foundation
import Testing

@testable import TingFi

/// 通知计数（NSLock 保护；回调在 post 线程同步执行）。
private final class PlaylistNotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == 0
    }
}

/// A5 用的哨兵错误（批内抛错路径）。
private struct PlaylistBatchTestError: Error {}

@MainActor
@Suite("歌单写入口广播（批 1 覆盖率）", .serialized)
struct PlaylistChangeBroadcastTests {
    // MARK: - 支撑

    /// 订阅 .playlistsChanged，返回计数与观察 token（调用方负责 removeObserver）。
    private static func observePlaylistsChanged() -> (counter: PlaylistNotificationCounter, token: NSObjectProtocol) {
        let counter = PlaylistNotificationCounter()
        let token = NotificationCenter.default.addObserver(
            forName: .playlistsChanged,
            object: nil,
            queue: nil
        ) { _ in
            counter.increment()
        }
        return (counter, token)
    }

    /// 每个用例先把批量状态归零：B/C 共享同一个单例，前置用例的 dirty 不能漏进来。
    private static func resetBatchState(_ coordinator: AppCoordinator) {
        coordinator.playlistMutationDepth = 0
        coordinator.playlistMutationDirty = false
    }

    /// 只删本测试建的歌单；失败只记日志（清理不掩盖被测断言）。
    private static func cleanUpPlaylist(_ playlistId: Int64) {
        do {
            try AppCoordinator.shared.deletePlaylist(playlistId: playlistId)
        } catch {
            AppLog.warn(.general, "codex-cov 清理歌单 \(playlistId) 失败：\(error)")
        }
    }

    /// 只删本测试建的曲目。
    private static func cleanUpTrack(_ stableId: String) {
        do {
            try DatabaseManager.shared.deleteTrack(byStableId: stableId)
        } catch {
            AppLog.warn(.general, "codex-cov 清理曲目 \(stableId) 失败：\(error)")
        }
    }

    // MARK: - A. 批量广播机制（纯内存）

    @Test("A1 批外 postPlaylistsChanged()：只广播 1 次")
    func singlePostOutsideBatchBroadcastsOnce() {
        let coordinator = AppCoordinator.shared
        Self.resetBatchState(coordinator)
        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        coordinator.postPlaylistsChanged()

        #expect(counter.count == 1)
        #expect(coordinator.playlistMutationDepth == 0)
    }

    @Test("A2 performPlaylistMutationBatch 内连发 3 次：整批只广播 1 次")
    func batchedPostsBroadcastOnce() {
        let coordinator = AppCoordinator.shared
        Self.resetBatchState(coordinator)
        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        coordinator.performPlaylistMutationBatch {
            for _ in 0 ..< 3 {
                coordinator.postPlaylistsChanged()
            }
        }

        #expect(counter.count == 1)
        #expect(coordinator.playlistMutationDepth == 0)
        #expect(coordinator.playlistMutationDirty == false)
    }

    @Test("A3 begin/end 空批（没 dirty）：0 次广播")
    func emptyBatchBroadcastsNothing() {
        let coordinator = AppCoordinator.shared
        Self.resetBatchState(coordinator)
        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        coordinator.beginPlaylistMutationBatch()
        coordinator.endPlaylistMutationBatch()

        #expect(counter.isEmpty)
        #expect(coordinator.playlistMutationDepth == 0)
    }

    @Test("A4 嵌套批（begin→begin→post→end→post→end）：只在最外层归零时广播 1 次")
    func nestedBatchBroadcastsOnce() {
        let coordinator = AppCoordinator.shared
        Self.resetBatchState(coordinator)
        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        coordinator.beginPlaylistMutationBatch() // depth 1
        coordinator.beginPlaylistMutationBatch() // depth 2
        coordinator.postPlaylistsChanged() // 只记 dirty
        coordinator.endPlaylistMutationBatch() // depth 1，不广播
        coordinator.postPlaylistsChanged() // 仍然只记 dirty
        coordinator.endPlaylistMutationBatch() // depth 0 → 广播 1 次

        #expect(counter.count == 1)
        #expect(coordinator.playlistMutationDepth == 0)
    }

    @Test("A5 批内抛错：depth 归零，随后批外 post 立刻广播 1 次（defer 收尾）")
    func throwingBatchStillResetsDepth() {
        let coordinator = AppCoordinator.shared
        Self.resetBatchState(coordinator)
        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        #expect(throws: PlaylistBatchTestError.self) {
            let _: Void = try coordinator.performPlaylistMutationBatch {
                throw PlaylistBatchTestError()
            }
        }

        #expect(counter.isEmpty)
        #expect(coordinator.playlistMutationDepth == 0)
        #expect(coordinator.playlistMutationDirty == false)

        // depth 卡住的话这里会只记 dirty、不发通知。
        coordinator.postPlaylistsChanged()
        #expect(counter.count == 1)
    }

    // MARK: - B. 写入口集成（真共享库）

    @Test("B 每个歌单写入口各广播 1 次；deletePlaylist 二次调用幂等不发")
    func writeEntriesBroadcastExactlyOnce() throws {
        let coordinator = AppCoordinator.shared
        Self.resetBatchState(coordinator)

        let runID = UUID().uuidString
        let prefix = "codex-cov-\(runID)"
        let stableIdA = "codex-cov-a-\(runID)"
        let stableIdB = "codex-cov-b-\(runID)"

        var createdPlaylistId: Int64?
        defer {
            if let id = createdPlaylistId { Self.cleanUpPlaylist(id) }
        }

        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        /// 记录「这一步相对上一步恰好 +1 次广播」。
        var last = counter.count
        func expectExactlyOneMore(_ step: String) {
            let delta = counter.count - last
            last = counter.count
            #expect(delta == 1, "\(step) 应恰好广播 1 次 .playlistsChanged，实际 \(delta) 次")
        }

        let playlist = try coordinator.createPlaylist(title: prefix)
        let playlistId = try #require(playlist.id)
        createdPlaylistId = playlistId
        expectExactlyOneMore("createPlaylist")

        try coordinator.addToPlaylist(playlistId: playlistId, trackStableId: stableIdA)
        expectExactlyOneMore("addToPlaylist(A)")

        try coordinator.addToPlaylist(playlistId: playlistId, trackStableId: stableIdB)
        expectExactlyOneMore("addToPlaylist(B)")

        try coordinator.reorderPlaylistItems(playlistId: playlistId, from: 0, to: 1)
        expectExactlyOneMore("reorderPlaylistItems")

        try coordinator.removeFromPlaylist(playlistId: playlistId, trackStableId: stableIdA)
        expectExactlyOneMore("removeFromPlaylist")

        try coordinator.renamePlaylist(playlistId: playlistId, newTitle: "\(prefix)-renamed")
        expectExactlyOneMore("renamePlaylist")

        try coordinator.updatePlaylistCustomCover(playlistId: playlistId, imagePath: nil)
        expectExactlyOneMore("updatePlaylistCustomCover")

        try coordinator.deletePlaylist(playlistId: playlistId)
        expectExactlyOneMore("deletePlaylist")

        // 幂等：歌单已不存在 → 早退，不再广播（也不抛错）。
        try coordinator.deletePlaylist(playlistId: playlistId)
        #expect(counter.count == last, "deletePlaylist 二次调用不应再广播")
        let remaining = try DatabaseManager.shared.getAllPlaylists()
        #expect(remaining.contains { $0.id == playlistId } == false)

        createdPlaylistId = nil // 已删，defer 不必再清
    }

    // MARK: - C. M3U 导入（真导入路径）

    @Test("C M3U 导入：建歌单 + 逐条入库，整批只广播 1 次")
    func m3uImportBroadcastsOnce() throws {
        let coordinator = AppCoordinator.shared
        let manager = DatabaseManager.shared
        Self.resetBatchState(coordinator)

        let runID = UUID().uuidString
        let fileName = "codex-cov-\(runID).mp3"
        let trackStableId = "codex-cov-m3u-\(runID)"
        let playlistBaseName = "codex-cov-m3u-\(runID)"

        // 曲库行只用于「仅文件名」匹配（M3UTrackMatcher ③），文件本身不需要存在。
        try manager.upsertTrack(
            Track(
                stableId: trackStableId,
                title: "codex-cov m3u",
                durationMs: 180_000,
                path: "codex-cov/\(fileName)",
                fileSize: 42
            )
        )

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-cov-m3u-\(runID)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let m3uURL = workDir.appendingPathComponent("\(playlistBaseName).m3u")
        let m3uText = """
        #EXTM3U
        #EXTINF:180,codex-cov m3u
        /tmp/codex-cov-m3u-\(runID)/\(fileName)
        """
        try Data(m3uText.utf8).write(to: m3uURL)

        var createdPlaylistId: Int64?
        defer {
            if let id = createdPlaylistId { Self.cleanUpPlaylist(id) }
            Self.cleanUpTrack(trackStableId)
            do {
                try FileManager.default.removeItem(at: workDir)
            } catch {
                AppLog.warn(.general, "codex-cov 清理临时目录失败：\(error)")
            }
        }

        let (counter, token) = Self.observePlaylistsChanged()
        defer { NotificationCenter.default.removeObserver(token) }

        let outcome = try coordinator.importM3UPlaylist(from: m3uURL)
        createdPlaylistId = outcome.playlist.id

        #expect(outcome.totalEntries == 1)
        #expect(outcome.matchedCount == 1)
        #expect(outcome.playlist.title == playlistBaseName)
        #expect(counter.count == 1, "整次导入应只广播 1 次，实际 \(counter.count) 次")
        #expect(coordinator.playlistMutationDepth == 0)

        let playlistId = try #require(outcome.playlist.id)
        let items = try manager.getPlaylistItems(playlistId: playlistId)
        #expect(items.map(\.trackStableId) == [trackStableId])
    }
}
