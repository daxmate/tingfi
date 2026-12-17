//
//  PlaybackQueuePlans.swift
//  TingFi
//
//  播放 / 队列的纯决策计划（S1 抽取片，2026-12-06）。
//
//  背景：PlayerEngine+Queue / +PlaybackControl 里的这些判定与引擎状态无关，只是几个
//  Bool/Int 的组合，但因散落在 @MainActor 单例方法里而完全测不到。本文件把它们收成
//  无副作用类型，**调用点只做「表达式搬家」**：调用次序、await 位置、guard 位置不变。
//
//  六项：
//    · PlaybackRatePlan    ← setPlaybackRate 的 bypass / SFB 复位判定
//    · QueueTargetIndex    ← next / previous 目标下标 + >3s 回开头判定
//    · QueueAdvancePlan    ← 载入后的「播 / SFB 恢复 / 标记暂停」三选一
//    · QueueReplacePlan    ← playTrack 的队列替换 + 随机锚点决策
//    · QueueInsertion      ← insertNext 的插入点
//    · QueueRestorePlan    ← restoreOriginalQueue 的差集补尾 + 当前曲定位
//
//  target: 跨平台纯逻辑（无 AVFoundation / UIKit 依赖，iOS + Mac 都编）。

import Foundation

// MARK: - 2.1 倍速计划

/// setPlaybackRate 的两个布尔判定（原代码在 `PlayerEngine+PlaybackControl.swift`）。
struct PlaybackRatePlan: Equatable {
    /// rate == 1.0 时 bypass timePitch（AVAudioUnitTimePitch 相位残留会导致 1.0 仍失真）。
    var bypassTimePitch: Bool
    /// SFB 引擎不支持变速 → 需要复位跟唱倍速显示。
    var resetKaraokeForSFB: Bool

    init(rate: Double, usingSFBEngine: Bool) {
        bypassTimePitch = (rate == 1.0)
        resetKaraokeForSFB = usingSFBEngine
    }
}

// MARK: - 2.2 上一首 / 下一首目标下标

/// next / previous 的目标下标（原表达式在 `PlayerEngine+Queue.swift`）。
///
/// ⚠️ `next` 是**无条件环形**（与原 `(currentIndex + 1) % playbackQueue.count` 一致），
/// 不是「重复模式下才环」——不要换成 `GaplessNextIndex`（那套还看 isRepeating/isLoopingSong）。
/// 调用点保证 `queueCount > 1`（`QueueStepPlan` 判定为 `.step` 时才会调用）。
enum QueueTargetIndex {
    static func next(queueCount: Int, currentIndex: Int) -> Int {
        (currentIndex + 1) % queueCount
    }

    static func previous(queueCount: Int, currentIndex: Int) -> Int {
        currentIndex > 0 ? currentIndex - 1 : queueCount - 1
    }

    /// 播放超过 3s 时「上一首」= 回到本曲开头，不换曲。
    static func previousShouldRestartCurrent(elapsed: Double) -> Bool {
        elapsed > 3.0
    }
}

/// 手动「上一首 / 下一首」要执行的动作。
enum QueueStepAction: Equatable {
    case none
    case restartCurrent
    case step
}

/// 手动切歌的动作判定（原 `PlaybackQueueSelection.canStep` guard 升级为三态）。
///
/// - 空队列：`.none`（维持旧 no-op）
/// - 单曲队列：`.restartCurrent`（下一首 / 上一首统一回到本曲开头，不看 elapsed）
/// - 多曲队列：next 恒 `.step`；previous 先按 >3s 回开头，否则 `.step`
enum QueueStepPlan {
    static func next(queueCount: Int) -> QueueStepAction {
        if queueCount <= 0 { return .none }
        return queueCount == 1 ? .restartCurrent : .step
    }

    static func previous(queueCount: Int, elapsed: Double) -> QueueStepAction {
        if queueCount <= 0 { return .none }
        if queueCount == 1 { return .restartCurrent }
        return QueueTargetIndex.previousShouldRestartCurrent(elapsed: elapsed) ? .restartCurrent : .step
    }
}

// MARK: - 2.3 载入后推进计划

/// 载入完成后的三种收尾动作（原三处 if/else 分支）。
enum QueueAdvancePlan: Equatable {
    /// 调 `play()` 起播。
    case playNow
    /// SFB 引擎且仍在播：只恢复 `.playing` 状态 + 定时器。
    case resumeSFB
    /// 不自动播：只把状态标成暂停（next 是 async 块，previous 是 MainActor 块）。
    case markPausedOnly

    static func make(autoplayRequested: Bool, usingSFBEngine: Bool, isPlaying: Bool) -> QueueAdvancePlan {
        guard autoplayRequested else { return .markPausedOnly }
        return usingSFBEngine && isPlaying ? .resumeSFB : .playNow
    }
}

// MARK: - 2.4 队列替换计划

/// playTrack 的「队列替换 + 当前曲定位 + 是否随后随机」决策。
///
/// ⚠️ 顺序敏感：调用点必须保持「替换队列 → 设 currentIndex → 设 currentTrack →
/// 记 originalQueue → normalize → 再 `shuffleQueue()`」。shuffleQueue 以
/// `playbackQueue[currentIndex]` 为锚搬到 index 0 —— 先 shuffle 后设 currentTrack
/// 会让用户点的歌不第一个播。
enum QueueReplacePlan {
    struct Plan: Equatable {
        var replacedQueue: [Track]
        var currentIndex: Int
        var shouldShuffleAfterReplace: Bool
    }

    static func make(track: Track, queue: [Track], isShuffled: Bool) -> Plan {
        let replacedQueue = queue.isEmpty ? [track] : queue
        let currentIndex = replacedQueue.firstIndex(where: { $0.stableId == track.stableId }) ?? 0
        return Plan(replacedQueue: replacedQueue, currentIndex: currentIndex, shouldShuffleAfterReplace: isShuffled)
    }
}

// MARK: - 2.5 插入点

/// insertNext 的插入点：当前曲之后，末端则追加。
enum QueueInsertion {
    static func indexAfterCurrent(currentIndex: Int, queueCount: Int) -> Int {
        min(currentIndex + 1, queueCount)
    }
}

// MARK: - 2.6 恢复原始队列计划

/// restoreOriginalQueue 的纯计算部分（DB 取曲留在调用点）。
///
/// 规则逐条对应原实现：
/// - 随机期间增删的曲目按 stableId 差集补回队尾（否则关闭随机时消失）；
/// - 当前曲在合并队列里 → 定位到它；否则下标夹到 `[0, count-1]`。
enum QueueRestorePlan {
    struct Plan: Equatable {
        var merged: [Track]
        var currentIndex: Int
        /// 补回队尾的「随机期间新增」数量（仅用于日志）。
        var additionsCount: Int
        /// 当前曲是否在合并队列里找到（原实现两分支只差日志与下标算法）。
        var didLocateCurrentTrack: Bool
    }

    static func make(
        restoredQueue: [Track],
        currentQueue: [Track],
        currentStableId: String?,
        currentIndex: Int
    ) -> Plan {
        let restoredIds = Set(restoredQueue.map(\.stableId))
        let additions = currentQueue.filter { !restoredIds.contains($0.stableId) }
        let merged = restoredQueue + additions

        if let currentStableId, let mergedIndex = merged.firstIndex(where: { $0.stableId == currentStableId }) {
            return Plan(
                merged: merged,
                currentIndex: mergedIndex,
                additionsCount: additions.count,
                didLocateCurrentTrack: true
            )
        }
        return Plan(
            merged: merged,
            currentIndex: min(currentIndex, max(0, merged.count - 1)),
            additionsCount: additions.count,
            didLocateCurrentTrack: false
        )
    }
}
