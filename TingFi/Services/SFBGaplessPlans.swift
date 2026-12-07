//
//  SFBGaplessPlans.swift
//  TingFi
//
//  macOS SFB 无缝预排的三段决策：候选判定 / 看门狗宽限 / 接续后的状态推进。
//
//  为什么单独成文件：这三段原先写在 `#if os(macOS)` 的
//  PlayerEngine+SFBGapless+Mac.swift 里，iOS 测试 target 编不到 —— 判定正确性只能靠
//  人读代码。抽成跨平台纯类型后，`+Mac` 只剩编排（预排 / 回调 / 兜底），
//  TingFiTests/SFBGaplessPlansTests.swift 逐条锁住原语义。
//
//  2026-12-07 B6b：从 PlayerEngine+SFBGapless+Mac.swift 逐字等价抽出（不改行为）。
//

import Foundation

/// macOS SFB 无缝预排的候选判定（纯逻辑）。
enum SFBGaplessPreloadDecision {
    /// 返回可预排的队列下标；nil = 本次不预排。
    ///
    /// 对应抽取前 `preloadSFBGaplessNextIfNeeded` 的 guard 链：
    /// 1. 非 SFB 引擎 / 未播放 / 正在载入 → 不排；
    /// 2. `GaplessNextIndex` 判定无下一首（单曲队列 / 单曲循环 / 末尾未开重复）→ 不排；
    /// 3. 下标越界（判定后队列被改短）→ 不排；
    /// 4. 已挂起的待接续曲就是它 → 不重复排。
    ///
    /// 9 个参数是抽取前 guard 链的逐字投影（只为可测，不引入上下文对象）。
    static func candidateIndex( // swiftlint:disable:this function_parameter_count
        usingSFBEngine: Bool,
        isPlaying: Bool,
        isLoadingTrack: Bool,
        queueCount: Int,
        currentIndex: Int,
        isRepeating: Bool,
        isLoopingSong: Bool,
        pendingStableId: String?,
        stableIdAt: (Int) -> String?
    ) -> Int? {
        guard usingSFBEngine, isPlaying, !isLoadingTrack else { return nil }
        guard let nextIndex = GaplessNextIndex.next(
            queueCount: queueCount,
            currentIndex: currentIndex,
            isRepeating: isRepeating,
            isLoopingSong: isLoopingSong
        ), nextIndex >= 0, nextIndex < queueCount else { return nil }
        guard stableIdAt(nextIndex) != pendingStableId else { return nil }
        return nextIndex
    }
}

/// 预排后曲终未按时接续的看门狗判定。
enum SFBGaplessStallDecision: Equatable {
    /// 首次判定：从 now 起开一个 grace 秒的等待窗口。
    case startWindow(deadline: Date)
    /// 窗口内：继续等引擎接续。
    case wait
    /// 窗口已过（含等号）：作废预排，回退普通切歌。
    case fallback

    static func make(deadline: Date?, now: Date, grace: TimeInterval = 2) -> Self {
        guard let deadline else { return .startWindow(deadline: now.addingTimeInterval(grace)) }
        return now >= deadline ? .fallback : .wait
    }
}

/// 引擎已无缝接续到预排曲时需要推进的状态。
struct SFBGaplessAdvance {
    let index: Int
    let track: Track
    let duration: Double
}

extension PlayerEngine {
    /// 引擎已无缝切到预排曲：只重置播放字段与状态，历史 / UI 刷新由调用方负责。
    ///
    /// 与抽取前 `handleSFBGaplessNextStarted` 的 11 行赋值逐字等价（顺序一致）；
    /// 其中 `duration` 由调用方取 `sfbAudioManager.duration`（本层不依赖音频管理器）。
    func applySFBGaplessAdvance(_ advance: SFBGaplessAdvance, now: Date = Date()) {
        currentIndex = advance.index
        currentTrack = advance.track
        duration = advance.duration
        playbackTime = 0
        playbackTimeUpdatedAt = now
        seekTimeOffset = 0
        nodeTimelineStartSampleTime = 0
        lastKnownPlaybackPosition = 0
        lastControlCenterUpdate = 0
        playbackState = .playing
        isPlaying = true
    }
}
