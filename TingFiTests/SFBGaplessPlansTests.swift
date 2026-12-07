//
//  SFBGaplessPlansTests.swift
//  TingFiTests
//
//  B6b：macOS SFB 无缝预排的三段纯决策（候选判定 / 看门狗宽限 / 接续状态推进）的行为锁定。
//
//  为什么需要：这三段原先写在 `#if os(macOS)` 的 PlayerEngine+SFBGapless+Mac.swift 里，
//  测试 target（iOS）编不到；抽到跨平台 SFBGaplessPlans.swift 后，这里逐条锁住抽取前的语义。
//
//  行为等价性：每个用例注释里的「锁定」指向抽取前的写法；applySFBGaplessAdvance 的断言
//  对应旧 `handleSFBGaplessNextStarted` 的 11 行赋值（顺序见生产文件注释）。
//
//  target: ios-only
//

import AVFoundation
import Foundation
import Testing

@testable import TingFi

/// 最小依赖替身：apply 不碰这四个面，方法留空即可 —— 只为构造不碰 .shared 的独立引擎实例。
@MainActor
private final class StubGaplessDependencies: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackRoutingControlling {
    var isAudioEngineRunning = false
    var isColdStartPlayPending = false

    // MARK: PlaybackAudioGraphControlling

    func ensureAudioEngineSetup(with _: AVAudioFormat?) {}
    func startAudioEngine() throws {}
    func stopAllCrossfadeDecks() {}

    @discardableResult
    func scheduleSegment(
        from _: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool { true }

    func playActivePlayerNode() {}

    // MARK: PlaybackAudioSessionControlling

    func ensureAudioSessionSetup() {}
    func activateAudioSession() throws {}

    // MARK: PlaybackTelemetryPublishing

    func nowPlayingElapsedTime() -> TimeInterval { 0 }
    func startPlaybackTimer() {}
    func stopPlaybackTimer() {}
    func recordPlaybackBegan(track _: Track?, at _: TimeInterval) {}
    func updateNowPlayingInfoEnhanced() {}
    func updateWidgetData() {}
    func startBackgroundMonitoring() {}
    func endBackgroundMonitoring() {}
    func stopSilentPlaybackForPause() {}
    func preloadAndScheduleNextIfNeeded() {}
    func ensureAudioSessionNotificationsSetup() {}
    func ensureRemoteCommandsSetup() {}

    // MARK: PlaybackRoutingControlling

    func ensureColdStartPlayback(reason _: String) {}
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() {}
    func reloadCurrentTrackThenReplay() {}
}

@MainActor
@Suite("SFBGaplessPlans：macOS 无缝预排的三段纯决策")
struct SFBGaplessPlansTests {
    private func makeTrack(_ id: String, durationMs: Int? = nil) -> Track {
        Track(stableId: id, title: id, durationMs: durationMs, path: "/tmp/tingfi-gapless-\(id).flac")
    }

    private func makeEngine() -> PlayerEngine {
        let deps = StubGaplessDependencies()
        return PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: deps,
            audioSession: deps,
            telemetry: deps,
            routing: deps
        ))
    }

    /// 候选判定入口：队列用 stableId 数组表达，越界下标返回 nil（与生产闭包同形）。
    private func candidate(
        usingSFBEngine: Bool = true,
        isPlaying: Bool = true,
        isLoadingTrack: Bool = false,
        queue: [String] = ["a", "b", "c"],
        currentIndex: Int = 0,
        isRepeating: Bool = false,
        isLoopingSong: Bool = false,
        pendingStableId: String? = nil
    ) -> Int? {
        SFBGaplessPreloadDecision.candidateIndex(
            usingSFBEngine: usingSFBEngine,
            isPlaying: isPlaying,
            isLoadingTrack: isLoadingTrack,
            queueCount: queue.count,
            currentIndex: currentIndex,
            isRepeating: isRepeating,
            isLoopingSong: isLoopingSong,
            pendingStableId: pendingStableId,
            stableIdAt: { queue.indices.contains($0) ? queue[$0] : nil }
        )
    }

    // MARK: - 候选判定

    /// 锁定旧 `guard usingSFBEngine, isPlaying, !isLoadingTrack else { return }`。
    @Test("非 SFB 引擎 → 不预排")
    func nonSFBEngineSkips() {
        #expect(candidate(usingSFBEngine: false) == nil)
    }

    @Test("未播放 → 不预排")
    func notPlayingSkips() {
        #expect(candidate(isPlaying: false) == nil)
    }

    @Test("正在载入曲目 → 不预排")
    func loadingTrackSkips() {
        #expect(candidate(isLoadingTrack: true) == nil)
    }

    /// 锁定 `GaplessNextIndex` 的单曲队列分支。
    @Test("单曲队列 → 不预排")
    func singleTrackQueueSkips() {
        #expect(candidate(queue: ["a"]) == nil)
    }

    /// 锁定 `GaplessNextIndex`：末尾且未开重复 → nil。
    @Test("队列末尾且未开重复 → 不预排")
    func queueEndWithoutRepeatSkips() {
        #expect(candidate(queue: ["a", "b", "c"], currentIndex: 2) == nil)
    }

    /// 锁定 `GaplessNextIndex`：末尾开重复 → 回队首。
    @Test("队列末尾开重复 → 回下标 0")
    func queueEndWithRepeatWraps() {
        #expect(candidate(queue: ["a", "b", "c"], currentIndex: 2, isRepeating: true) == 0)
    }

    /// 锁定 `GaplessNextIndex`：单曲循环不预排（同曲循环由曲终重载处理）。
    @Test("单曲循环 → 不预排")
    func loopingSongSkips() {
        #expect(candidate(isLoopingSong: true) == nil)
    }

    /// 锁定旧 `guard sfbPendingGaplessNext?.stableId != candidate.stableId else { return }`。
    @Test("已挂起的待接续曲就是候选 → 不重复预排")
    func alreadyPendingSkips() {
        #expect(candidate(currentIndex: 0, pendingStableId: "b") == nil)
    }

    @Test("待接续曲是别的曲目 → 允许预排")
    func differentPendingStillPreloads() {
        #expect(candidate(currentIndex: 0, pendingStableId: "c") == 1)
    }

    /// 正常前进：非末尾取下一首。
    @Test("正常前进 → 当前下标 + 1")
    func normalAdvance() {
        #expect(candidate(currentIndex: 0) == 1)
        #expect(candidate(queue: ["a", "b", "c", "d"], currentIndex: 1) == 2)
    }

    // MARK: - 看门狗判定

    @Test("无 deadline → 开 2s 宽限窗口")
    func watchdogStartsWindow() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(SFBGaplessStallDecision.make(deadline: nil, now: now)
            == .startWindow(deadline: now.addingTimeInterval(2)))
    }

    @Test("自定义 grace → 窗口按 grace 计算")
    func watchdogRespectsGrace() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(SFBGaplessStallDecision.make(deadline: nil, now: now, grace: 5)
            == .startWindow(deadline: now.addingTimeInterval(5)))
    }

    @Test("窗口内 → 继续等待")
    func watchdogWaits() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(SFBGaplessStallDecision.make(deadline: now.addingTimeInterval(1), now: now) == .wait)
    }

    @Test("已过 deadline → 回退普通切歌")
    func watchdogFallsBack() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(SFBGaplessStallDecision.make(deadline: now.addingTimeInterval(-1), now: now) == .fallback)
    }

    /// 锁定旧 `guard Date() >= deadline else { return }`：边界含等号。
    @Test("now == deadline → 回退（边界含等号）")
    func watchdogFallsBackOnExactDeadline() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(SFBGaplessStallDecision.make(deadline: now, now: now) == .fallback)
    }

    // MARK: - 接续状态推进

    /// 锁定旧 `handleSFBGaplessNextStarted` 的 11 行赋值（顺序：index → track → duration →
    /// playbackTime → 时间戳 → seek 偏移 → 采样时间 → 缓存位置 → 控制中心 → 状态 → isPlaying）。
    @Test("applySFBGaplessAdvance：11 个字段全部推进，now 原样落到时间戳")
    func applyAdvanceResetsPlaybackFields() {
        let engine = makeEngine()
        let current = makeTrack("current", durationMs: 3_000)
        let next = makeTrack("next", durationMs: 42_000)

        engine.playbackQueue = [current, next]
        engine.currentIndex = 0
        engine.currentTrack = current
        engine.duration = 3
        engine.playbackTime = 2.5
        engine.seekTimeOffset = 1.25
        engine.nodeTimelineStartSampleTime = 44_100
        engine.lastKnownPlaybackPosition = 2.4
        engine.lastControlCenterUpdate = 99
        engine.playbackState = .paused
        engine.isPlaying = false

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        engine.applySFBGaplessAdvance(
            SFBGaplessAdvance(index: 1, track: next, duration: 42),
            now: now
        )

        #expect(engine.currentIndex == 1)
        #expect(engine.currentTrack?.stableId == "next")
        #expect(engine.duration == 42)
        #expect(engine.playbackTime == 0)
        #expect(engine.playbackTimeUpdatedAt == now)
        #expect(engine.seekTimeOffset == 0)
        #expect(engine.nodeTimelineStartSampleTime == 0)
        #expect(engine.lastKnownPlaybackPosition == 0)
        #expect(engine.lastControlCenterUpdate == 0)
        #expect(engine.playbackState == .playing)
        #expect(engine.isPlaying)
    }

    /// 默认参数 `now = Date()`：不传时用当前时刻（生产调用不显式传 now）。
    @Test("applySFBGaplessAdvance：默认 now 取当前时刻")
    func applyAdvanceDefaultsToNow() {
        let engine = makeEngine()
        let next = makeTrack("next")

        let before = Date()
        engine.applySFBGaplessAdvance(SFBGaplessAdvance(index: 0, track: next, duration: 1))
        let after = Date()

        #expect(engine.playbackTimeUpdatedAt >= before)
        #expect(engine.playbackTimeUpdatedAt <= after)
        #expect(engine.currentTrack?.stableId == "next")
    }
}
