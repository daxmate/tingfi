//
//  PlaybackQueuePlansTests.swift
//  TingFiTests
//
//  S1 纯决策抽取片的行为锁定（2026-12-06）。
//
//  每个用例注释里的「锁定」指向**抽取前**的旧表达式（文件 + 旧行号 + 原文），
//  证明新纯函数与原实现是同一表达式，重构零行为变化。
//
//  target: ios-only（纯逻辑，无 AVFoundation；产品侧类型 iOS/Mac 共享）
//

import Foundation
import Testing

@testable import TingFi

private func fixture(_ id: String) -> Track {
    Track(stableId: id, title: id, path: "/tmp/\(id).flac")
}

// MARK: - 2.1 倍速计划

@Suite("PlaybackRatePlan：倍速的两个布尔判定")
struct PlaybackRatePlanTests {
    /// 锁定 `PlayerEngine+PlaybackControl.swift:22` 旧 `shouldBypassEffect = (rate == 1.0)`。
    @Test("rate 1.0 → bypass（native）")
    func bypassAtExactOne() {
        let plan = PlaybackRatePlan(rate: 1.0, usingSFBEngine: false)
        #expect(plan.bypassTimePitch)
        #expect(!plan.resetKaraokeForSFB)
    }

    /// 锁定同上：非 1.0（0.75 / 1.25 / 0）都走 DSP，不 bypass。
    @Test("rate 非 1.0 → 不 bypass")
    func noBypassWhenNotOne() {
        #expect(!PlaybackRatePlan(rate: 0.75, usingSFBEngine: false).bypassTimePitch)
        #expect(!PlaybackRatePlan(rate: 1.25, usingSFBEngine: false).bypassTimePitch)
        #expect(!PlaybackRatePlan(rate: 0, usingSFBEngine: false).bypassTimePitch)
    }

    /// 锁定 `PlayerEngine+PlaybackControl.swift:25` 旧 `if usingSFBEngine { resetSpeedForUnsupportedEngine() }`。
    @Test("SFB 引擎 → 复位跟唱倍速（与 rate 无关）")
    func resetsKaraokeOnlyForSFB() {
        #expect(PlaybackRatePlan(rate: 1.0, usingSFBEngine: true).resetKaraokeForSFB)
        #expect(PlaybackRatePlan(rate: 0.7, usingSFBEngine: true).resetKaraokeForSFB)
        #expect(!PlaybackRatePlan(rate: 0.7, usingSFBEngine: false).resetKaraokeForSFB)
    }
}

// MARK: - 2.2 目标下标

@Suite("QueueTargetIndex：上一首 / 下一首目标下标")
struct QueueTargetIndexTests {
    /// 锁定 `PlayerEngine+Queue.swift:122` 旧 `currentIndex = (currentIndex + 1) % playbackQueue.count`
    /// （同一表达式也用于 :118 crossfade 目标）——**无条件环形**，不看重复模式。
    @Test("next 环形 +1（含跨队尾）", arguments: [
        (2, 0, 1), (2, 1, 0),
        (5, 3, 4), (5, 4, 0),
        (3, 0, 1),
    ])
    func nextWraps(queueCount: Int, currentIndex: Int, expected: Int) {
        #expect(QueueTargetIndex.next(queueCount: queueCount, currentIndex: currentIndex) == expected)
    }

    /// 单曲队列（QueueStepPlan 判定为 .restartCurrent，实际不会走到这里）：环形回自身，锁定旧式取值。
    @Test("next 单曲 → 回自身")
    func nextSingleTrack() {
        #expect(QueueTargetIndex.next(queueCount: 1, currentIndex: 0) == 0)
    }

    /// 锁定 `PlayerEngine+Queue.swift:171` 旧 `currentIndex > 0 ? currentIndex - 1 : playbackQueue.count - 1`。
    @Test("previous 队首回队尾，其余 -1", arguments: [
        (5, 0, 4), (5, 1, 0), (5, 3, 2),
        (2, 1, 0), (2, 0, 1),
    ])
    func previousWraps(queueCount: Int, currentIndex: Int, expected: Int) {
        #expect(QueueTargetIndex.previous(queueCount: queueCount, currentIndex: currentIndex) == expected)
    }

    /// 锁定 `PlayerEngine+Queue.swift:156` 旧 `if playbackTime > 3.0`（严格大于：3.0 本身不触发）。
    @Test(">3s 回开头：边界 3.0 不触发", arguments: [
        (0.0, false), (2.999, false), (3.0, false), (3.001, true), (10.0, true),
    ])
    func restartCurrentOnlyAfterThreeSeconds(elapsed: Double, expected: Bool) {
        #expect(QueueTargetIndex.previousShouldRestartCurrent(elapsed: elapsed) == expected)
    }
}

@Suite("QueueStepPlan：空队列 / 单曲回开头 / 多曲推进")
struct QueueStepPlanTests {
    @Test("空队列：next / previous 都 none")
    func emptyQueueIsNone() {
        #expect(QueueStepPlan.next(queueCount: 0) == .none)
        #expect(QueueStepPlan.previous(queueCount: 0, elapsed: 10) == .none)
    }

    @Test("单曲队列：next / previous 统一 restartCurrent（previous 不看 elapsed）", arguments: [
        -1.0, 0.0, 2.0, 3.0, 3.001, 100.0,
    ])
    func singleTrackRestartsCurrent(elapsed: Double) {
        #expect(QueueStepPlan.next(queueCount: 1) == .restartCurrent)
        #expect(QueueStepPlan.previous(queueCount: 1, elapsed: elapsed) == .restartCurrent)
    }

    @Test("多曲队列：next 恒 step；previous >3s 回开头，否则 step", arguments: [
        (2, 0.0, QueueStepAction.step),
        (2, 3.0, QueueStepAction.step),
        (2, 3.001, QueueStepAction.restartCurrent),
        (10, 5.0, QueueStepAction.restartCurrent),
    ])
    func multiTrackStepsOrRestarts(queueCount: Int, elapsed: Double, expected: QueueStepAction) {
        #expect(QueueStepPlan.next(queueCount: queueCount) == .step)
        #expect(QueueStepPlan.previous(queueCount: queueCount, elapsed: elapsed) == expected)
    }
}

// MARK: - 2.3 载入后推进

@Suite("QueueAdvancePlan：播 / SFB 恢复 / 标记暂停")
struct QueueAdvancePlanTests {
    /// 锁定 `PlayerEngine+Queue.swift:127-145`：旧 if 先判 autoplay，else（暂停块）优先于 SFB 判定。
    @Test("不自动播 → markPausedOnly（即使 SFB 且仍在播）")
    func pausedWinsOverSFB() {
        #expect(QueueAdvancePlan.make(autoplayRequested: false, usingSFBEngine: true, isPlaying: true) == .markPausedOnly)
        #expect(QueueAdvancePlan.make(autoplayRequested: false, usingSFBEngine: false, isPlaying: false) == .markPausedOnly)
    }

    /// 锁定同处旧 `if usingSFBEngine && isPlaying { .playing + timer } else { play() }`。
    @Test("自动播 + SFB 仍在播 → resumeSFB")
    func resumesSFB() {
        #expect(QueueAdvancePlan.make(autoplayRequested: true, usingSFBEngine: true, isPlaying: true) == .resumeSFB)
    }

    @Test("自动播 + 非 SFB → playNow（含 native 且 isPlaying）", arguments: [
        (false, false), (false, true), (true, false),
    ])
    func playsNatively(usingSFBEngine: Bool, isPlaying: Bool) {
        #expect(QueueAdvancePlan.make(autoplayRequested: true, usingSFBEngine: usingSFBEngine, isPlaying: isPlaying) == .playNow)
    }

    /// 锁定 `PlayerEngine+Queue.swift:100-106`（playTrack 尾）：autoplay 恒 true 时只有两种结果。
    @Test("playTrack 恒接播：不会返回 markPausedOnly")
    func playTrackNeverPauses() {
        #expect(QueueAdvancePlan.make(autoplayRequested: true, usingSFBEngine: true, isPlaying: false) == .playNow)
        #expect(QueueAdvancePlan.make(autoplayRequested: true, usingSFBEngine: true, isPlaying: true) == .resumeSFB)
    }
}

// MARK: - 2.4 队列替换

@Suite("QueueReplacePlan：替换队列 + 当前曲定位 + 随机标记")
struct QueueReplacePlanTests {
    /// 锁定 `PlayerEngine+Queue.swift:79` 旧 `queue.isEmpty ? [track] : queue`。
    @Test("空队列 → 单曲队列，index 0")
    func emptyQueueBecomesSingle() {
        let track = fixture("a")
        let plan = QueueReplacePlan.make(track: track, queue: [], isShuffled: false)
        #expect(plan.replacedQueue == [track])
        #expect(plan.currentIndex == 0)
        #expect(!plan.shouldShuffleAfterReplace)
    }

    /// 锁定 `PlayerEngine+Queue.swift:80` 旧 `firstIndex(where: stableId) ?? 0`。
    @Test("队列里定位点播曲（不重排队列）")
    func locatesPickedTrack() {
        let queue = [fixture("a"), fixture("b"), fixture("c")]
        let plan = QueueReplacePlan.make(track: queue[2], queue: queue, isShuffled: false)
        #expect(plan.replacedQueue.map(\.stableId) == ["a", "b", "c"])
        #expect(plan.currentIndex == 2)
    }

    /// 锁定旧式 `?? 0`：点播曲不在传入队列里时回落 0，队列原样保留。
    @Test("点播曲不在队列 → index 0，队列不变")
    func missingTrackFallsBackToZero() {
        let queue = [fixture("a"), fixture("b")]
        let plan = QueueReplacePlan.make(track: fixture("zzz"), queue: queue, isShuffled: false)
        #expect(plan.replacedQueue.map(\.stableId) == ["a", "b"])
        #expect(plan.currentIndex == 0)
    }

    /// 锁定 `PlayerEngine+Queue.swift:93` 旧 `if isShuffled { shuffleQueue() }`：
    /// 计划只带出标记，**不**在计划里重排（锚点留待调用点 shuffleQueue 处理）。
    @Test("随机标记原样带出，计划本身不重排")
    func shuffleFlagPassedThroughWithoutReordering() {
        let queue = [fixture("a"), fixture("b"), fixture("c")]
        let plan = QueueReplacePlan.make(track: queue[1], queue: queue, isShuffled: true)
        #expect(plan.shouldShuffleAfterReplace)
        #expect(plan.replacedQueue.map(\.stableId) == ["a", "b", "c"])
        #expect(plan.currentIndex == 1)
    }

    /// 重复 stableId：firstIndex 语义（取第一个），锁定旧式。
    @Test("重复 stableId 取第一个")
    func duplicateStableIdUsesFirst() {
        let queue = [fixture("a"), fixture("b"), fixture("a")]
        let plan = QueueReplacePlan.make(track: queue[2], queue: queue, isShuffled: false)
        #expect(plan.currentIndex == 0)
    }
}

// MARK: - 2.5 插入点

@Suite("QueueInsertion：insertNext 插入点")
struct QueueInsertionTests {
    /// 锁定 `PlayerEngine+Queue.swift:209-210` 旧 `min(currentIndex + 1, playbackQueue.count)`。
    @Test("插到当前曲之后", arguments: [
        (0, 3, 1), (1, 3, 2), (2, 3, 3),
        (0, 1, 1), (0, 0, 0),
        (4, 2, 2),
    ])
    func insertAfterCurrent(currentIndex: Int, queueCount: Int, expected: Int) {
        #expect(QueueInsertion.indexAfterCurrent(currentIndex: currentIndex, queueCount: queueCount) == expected)
    }
}

// MARK: - 2.6 恢复原始队列

@Suite("QueueRestorePlan：差集补尾 + 当前曲定位")
struct QueueRestorePlanTests {
    /// 锁定 `PlayerEngine+Queue.swift:450-452` 旧「Set(restoredIds) + filter + restoredQueue + additions」。
    @Test("无新增：合并 = 原队列，当前曲定位")
    func noAdditions() {
        let restored = [fixture("a"), fixture("b")]
        let plan = QueueRestorePlan.make(
            restoredQueue: restored,
            currentQueue: [fixture("b"), fixture("a")],
            currentStableId: "a",
            currentIndex: 1
        )
        #expect(plan.merged.map(\.stableId) == ["a", "b"])
        #expect(plan.currentIndex == 0)
        #expect(plan.additionsCount == 0)
        #expect(plan.didLocateCurrentTrack)
    }

    /// 随机期间新增曲目按 stableId 差集补到队尾（旧 449-453）。
    @Test("随机期新增补队尾，顺序保持")
    func appendsAdditions() {
        let restored = [fixture("a"), fixture("b")]
        let plan = QueueRestorePlan.make(
            restoredQueue: restored,
            currentQueue: [fixture("b"), fixture("x"), fixture("y")],
            currentStableId: "y",
            currentIndex: 2
        )
        #expect(plan.merged.map(\.stableId) == ["a", "b", "x", "y"])
        #expect(plan.currentIndex == 3)
        #expect(plan.additionsCount == 2)
        #expect(plan.didLocateCurrentTrack)
    }

    /// 差集按 stableId：恢复队列里已有的曲目即使当前队列也在，也不重复追加。
    @Test("差集不重复追加已存在曲目")
    func doesNotDuplicateExisting() {
        let restored = [fixture("a"), fixture("b")]
        let plan = QueueRestorePlan.make(
            restoredQueue: restored,
            currentQueue: [fixture("a"), fixture("b"), fixture("b")],
            currentStableId: "b",
            currentIndex: 0
        )
        #expect(plan.merged.map(\.stableId) == ["a", "b"])
        #expect(plan.additionsCount == 0)
        #expect(plan.currentIndex == 1)
    }

    /// 锁定 `PlayerEngine+Queue.swift:456-465` 旧 else：当前曲找不到时下标夹到 [0, count-1]，不写日志。
    @Test("当前曲找不到 → 夹下标 + didLocate=false", arguments: [
        (7, 3, 2), (2, 3, 2), (0, 3, 0), (5, 1, 0),
    ])
    func clampsWhenNotLocated(currentIndex: Int, restoredCount: Int, expected: Int) {
        let restored = (0 ..< restoredCount).map { fixture("r\($0)") }
        let plan = QueueRestorePlan.make(
            restoredQueue: restored,
            currentQueue: restored,
            currentStableId: "not-in-queue",
            currentIndex: currentIndex
        )
        #expect(plan.currentIndex == expected)
        #expect(!plan.didLocateCurrentTrack)
        #expect(plan.additionsCount == 0)
    }

    @Test("当前曲 nil → 同样夹下标、不定位")
    func nilCurrentTrack() {
        let restored = [fixture("a"), fixture("b")]
        let plan = QueueRestorePlan.make(
            restoredQueue: restored,
            currentQueue: restored,
            currentStableId: nil,
            currentIndex: 5
        )
        #expect(plan.currentIndex == 1)
        #expect(!plan.didLocateCurrentTrack)
    }
}
