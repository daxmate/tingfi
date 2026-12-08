//
//  PlaybackQueuePruningTests.swift
//  TingFiTests
//
//  批 4 / 审计 PL01：删歌后播放队列联动的行为锁定（2026-12-08）。
//
//  用例注释里的「锁定」指向**抽取前**的旧实现（`Mac/MacTrackContextMenu.swift`
//  `handleDeletedTracksInPlayback`，批 4 前 :408-444），证明新纯函数与原实现是同一表达式，
//  本次抽取 + 两端接入零行为变化。
//
//  target: ios-only（纯逻辑 + 源码静态断言，无 AVFoundation 实例化）
//

import Foundation
import Testing

@testable import TingFi

private func fixture(_ id: String) -> Track {
    Track(stableId: id, title: id, path: "/tmp/\(id).flac")
}

@Suite("PlaybackQueueDecision：删歌后的队列决策（与原 Mac 实现逐行等价）")
struct PlaybackQueueDecisionTests {
    /// 锁定旧实现 `remaining.count != playbackQueue.count` 判据：被删项不在队列里 → 无变化。
    @Test("被删曲目不在队列里 → none")
    func noChangeWhenDeletedNotInQueue() {
        let a = fixture("a")
        let decision = PlaybackQueueDecision.decide(queue: [a], current: a, deleted: ["z"])
        #expect(decision == .none)
    }

    @Test("空队列 + 空被删集合 → none（且不崩）")
    func emptyQueueAndEmptyDeletion() {
        #expect(PlaybackQueueDecision.decide(queue: [], current: nil, deleted: []) == .none)
        #expect(PlaybackQueueDecision.decide(queue: [], current: nil, deleted: ["a"]) == .none)
    }

    /// 锁定旧实现 `deletedIndex = playbackQueue.firstIndex { ... } ?? 0`：
    /// 队列 [a,b,c,d]、当前 b、删 {b} → 原下标 1 → remaining[1] = c。
    @Test("当前曲被删且队列有剩余 → advance 取原下标同位置")
    func advanceAtOriginalIndex() {
        let queue = ["a", "b", "c", "d"].map(fixture)
        let decision = PlaybackQueueDecision.decide(
            queue: queue,
            current: queue[1],
            deleted: ["b"]
        )
        #expect(decision == .advance(next: queue[2], remaining: [queue[0], queue[2], queue[3]]))
    }

    /// 锁定旧实现 `remaining[deletedIndex % remaining.count]`：越界回队首。
    @Test("当前曲是队尾（原下标越界）→ advance 取模回队首")
    func advanceWrapsToHead() {
        let queue = ["a", "b", "c"].map(fixture)
        let decision = PlaybackQueueDecision.decide(
            queue: queue,
            current: queue[2],
            deleted: ["c"]
        )
        #expect(decision == .advance(next: queue[0], remaining: [queue[0], queue[1]]))
    }

    /// 锁定旧实现：`deletedIndex` 取的是**队列里第一个被删项**的下标（不一定是当前曲的下标）。
    /// 队列 [a,b,c]、当前 c、删 {a,c} → 首个被删下标 0 → remaining[0] = b。
    @Test("前项也被删 → advance 仍按首个被删下标（与旧实现一致）")
    func advanceUsesFirstDeletedIndex() {
        let queue = ["a", "b", "c"].map(fixture)
        let decision = PlaybackQueueDecision.decide(
            queue: queue,
            current: queue[2],
            deleted: ["a", "c"]
        )
        #expect(decision == .advance(next: queue[1], remaining: [queue[1]]))
    }

    /// 锁定旧实现 `if remaining.isEmpty { ... stop } `：当前曲被删且无剩余 → stopAndClear。
    @Test("当前曲被删且队列无剩余 → stopAndClear")
    func stopWhenNothingLeft() {
        let only = fixture("a")
        #expect(
            PlaybackQueueDecision.decide(queue: [only], current: only, deleted: ["a"]) == .stopAndClear
        )
    }

    /// 锁定旧实现 `else if remaining.count != playbackQueue.count` → 替换队列。
    @Test("仅删后续曲目（当前曲保留）→ replaceQueue")
    func replaceWhenLaterTrackDeleted() {
        let queue = ["a", "b", "c"].map(fixture)
        let decision = PlaybackQueueDecision.decide(
            queue: queue,
            current: queue[0],
            deleted: ["c"]
        )
        #expect(decision == .replaceQueue([queue[0], queue[1]]))
    }

    /// 锁定旧实现：当前曲为 nil 时 `currentWasDeleted == false` → 走「队列变短」分支。
    @Test("队列全被删但无当前曲 → replaceQueue([])（不是 stopAndClear）")
    func allDeletedWithoutCurrent() {
        let queue = ["a", "b"].map(fixture)
        #expect(PlaybackQueueDecision.decide(queue: queue, current: nil, deleted: ["a", "b"]) == .replaceQueue([]))
    }
}

@Suite("PlaybackQueuePruner：服务层接入的形状契约")
struct PlaybackQueuePrunerWiringTests {
    /// 与既有形状契约同口径：读源码做静态断言（不靠人记得接）。
    private static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// 自证用判据（正向命中 / 反向不命中各一条用例）。
    private static func hasPrunerWiring(_ code: String) -> Bool {
        code.contains("PlaybackQueuePruner.applyDeleted(")
            && code.contains("PlayerEngine.shared")
            && code.contains("deletedStableIds")
    }

    @Test("判据自证：命中/不命中都判得出来（防静默失效）")
    func scannerSelfProof() throws {
        #expect(Self.hasPrunerWiring("Task { await PlaybackQueuePruner.applyDeleted(deleted, to: PlayerEngine.shared) }; let deleted = outcome.deletedStableIds"))
        #expect(!Self.hasPrunerWiring("NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)"))
        #expect(!Self.hasPrunerWiring("let deleted = outcome.deletedStableIds"))
    }

    /// iOS 生产入口 `TrackDeletionService.delete(items:)` 必须在发完 libraryNeedsRefresh 之后接队列联动。
    @Test("TrackDeletionService.delete(items:) 已接入 PlaybackQueuePruner")
    func serviceEntryCallsPruner() throws {
        let path = Self.repositoryRoot.appendingPathComponent("TingFi/Services/TrackDeletionService.swift")
        let source = try String(contentsOf: path, encoding: .utf8)
        #expect(Self.hasPrunerWiring(source), "TrackDeletionService.delete(items:) 必须调用 PlaybackQueuePruner（审计 PL01）")
    }

    /// 唯一入口：旧的 Mac 私有实现必须已删除（不得留第二份队列数学）。
    @Test("Mac 私有 handleDeletedTracksInPlayback 已删除（唯一入口）")
    func macPrivateImplementationRemoved() throws {
        let dir = Self.repositoryRoot.appendingPathComponent("TingFi/Mac")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        for file in files where file.hasSuffix(".swift") {
            let source = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            #expect(!source.contains("handleDeletedTracksInPlayback("), "\(file) 仍保留第二份队列联动实现")
            #expect(!source.contains("deletedIndex % remaining.count"), "\(file) 仍保留第二份下标数学")
        }
    }
}
