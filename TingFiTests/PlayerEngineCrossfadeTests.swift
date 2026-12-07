//
//  PlayerEngineCrossfadeTests.swift
//  TingFiTests
//
//  Q7 第二阶段 B2：交叉淡化双 deck 路径（PlayerEngine+Crossfade）的分支回归。
//
//  为什么需要：淡化状态机（武装 → 触发 → 包络 tick → commit → 收尾）原先直接操作
//  AVAudioPlayerNode / 定时器 / Date()，模拟器测试既没有音频设备也不该起真实定时器。
//  B2 把这些出口收进 PlayerEngineDependencies（decks / timers / clock），这里用替身
//  驱动整条链路，锁住每个分支的**外部可观察行为**（排到哪个 deck、增益几何、状态迁移、
//  遥测出口），不复制播放实现。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

// MARK: - 替身

/// deck 出口替身：同步记录节点操作，不碰真实音频图。
@MainActor
final class B2FakeDecks: PlaybackDeckControlling {
    struct Scheduled {
        let deck: CrossfadeDeck
        let startFrame: AVAudioFramePosition
        let frameCount: AVAudioFrameCount
    }

    var engineRunning = true
    var activePlaying = false
    var elapsedByDeck: [CrossfadeDeck: Double] = [:]
    var sampleTime: AVAudioFramePosition?

    private(set) var log: [String] = []
    private(set) var scheduled: [Scheduled] = []
    private(set) var gains: [String: Float] = [:]

    var isAudioEngineRunning: Bool { engineRunning }
    var isActiveDeckPlaying: Bool { activePlaying }

    func stopAndResetDeck(_ deck: CrossfadeDeck) {
        log.append("stop:\(deck.rawValue)")
    }

    func playDeck(_ deck: CrossfadeDeck) {
        log.append("play:\(deck.rawValue)")
    }

    func scheduleDeckSegment(
        _ deck: CrossfadeDeck,
        file _: AVAudioFile,
        startingFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        completion _: @escaping @Sendable () -> Void
    ) {
        log.append("schedule:\(deck.rawValue)")
        scheduled.append(Scheduled(deck: deck, startFrame: startingFrame, frameCount: frameCount))
    }

    func setDeckGain(_ deck: CrossfadeDeck, decibels: Float) {
        gains[deck.rawValue] = decibels
    }

    func deckElapsedSeconds(_ deck: CrossfadeDeck, sampleRate _: Double) -> Double {
        elapsedByDeck[deck] ?? 0
    }

    func activeDeckSampleTime() -> AVAudioFramePosition? {
        sampleTime
    }
}

/// 定时器工厂替身：只记录间隔，返回未调度的 Timer（可 invalidate，不会自己响）。
@MainActor
final class B2FakeTimers: PlaybackTimerScheduling {
    private(set) var intervals: [TimeInterval] = []

    func scheduleRepeating(
        interval: TimeInterval,
        fire _: @escaping @Sendable @MainActor () -> Void
    ) -> Timer {
        intervals.append(interval)
        return Timer(timeInterval: interval, repeats: true) { _ in }
    }
}

/// 受控时钟：淡化进度由测试决定，不依赖真实时间。
@MainActor
final class B2FakeClock: PlaybackClockProviding {
    var now: Date

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.now = now
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

/// 遥测替身：记录 history / Now Playing / 小组件 / 后台监控 / 预载出口。
@MainActor
final class B2FakeTelemetry: PlaybackTelemetryPublishing, PlaybackPauseStopPublishing {
    private(set) var calls: [String] = []
    var elapsed: TimeInterval = 0

    func nowPlayingElapsedTime() -> TimeInterval { elapsed }
    func startPlaybackTimer() { calls.append("startTimer") }
    func stopPlaybackTimer() { calls.append("stopTimer") }
    func recordPlaybackBegan(track _: Track?, at _: TimeInterval) { calls.append("historyBegan") }
    func updateNowPlayingInfoEnhanced() { calls.append("nowPlaying") }
    func updateWidgetData() { calls.append("widget") }
    func startBackgroundMonitoring() { calls.append("startBackground") }
    func endBackgroundMonitoring() { calls.append("endBackground") }
    func stopSilentPlaybackForPause() { calls.append("stopSilent") }
    func preloadAndScheduleNextIfNeeded() { calls.append("preloadNext") }
    func ensureAudioSessionNotificationsSetup() { calls.append("sessionNotifications") }
    func ensureRemoteCommandsSetup() { calls.append("remoteCommands") }

    func recordPlaybackPaused(track _: Track?, at _: TimeInterval) { calls.append("historyPaused") }
    func recordPlaybackEnded(track _: Track?, at _: TimeInterval) { calls.append("historyEnded") }
    func savePlayerState() { calls.append("saveState") }
}

@MainActor
final class B2FakeAudioGraph: PlaybackAudioGraphControlling {
    var running = false
    var isAudioEngineRunning: Bool { running }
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
}

@MainActor
final class B2FakeAudioSession: PlaybackAudioSessionControlling {
    func ensureAudioSessionSetup() {}
    func activateAudioSession() throws {}
}

@MainActor
final class B2FakeRouting: PlaybackRoutingControlling {
    var isColdStartPlayPending = false
    func ensureColdStartPlayback(reason _: String) {}
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() {}
    func reloadCurrentTrackThenReplay() {}
}

// MARK: - 固定装置

enum B2AudioFixture {
    /// 临时 PCM WAV：只做文件读写，不碰音频硬件。
    @MainActor
    static func makeFile(frames: AVAudioFrameCount, sampleRate: Double = 44_100) throws -> AVAudioFile {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-b2-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        var writer: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings)
        let processingFormat = try #require(writer?.processingFormat)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        try writer?.write(from: buffer)
        writer = nil
        return try AVAudioFile(forReading: url)
    }
}

@MainActor
struct B2Harness {
    let engine: PlayerEngine
    let decks: B2FakeDecks
    let timers: B2FakeTimers
    let clock: B2FakeClock
    let telemetry: B2FakeTelemetry

    init() {
        let decks = B2FakeDecks()
        let timers = B2FakeTimers()
        let clock = B2FakeClock()
        let telemetry = B2FakeTelemetry()
        engine = PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: B2FakeAudioGraph(),
            audioSession: B2FakeAudioSession(),
            telemetry: telemetry,
            routing: B2FakeRouting(),
            decks: decks,
            timers: timers,
            clock: clock
        ))
        self.decks = decks
        self.timers = timers
        self.clock = clock
        self.telemetry = telemetry
    }

    /// 「当前曲在播、下一首已预载」的常规现场（剩余 90s，足够 4s 淡化）。
    @discardableResult
    func primeContext(frames: AVAudioFrameCount = 441_000) throws -> (current: Track, next: Track) {
        let current = Track(stableId: "cf-current", title: "current", path: "/tmp/cf-current.flac")
        let next = Track(stableId: "cf-next", title: "next", path: "/tmp/cf-next.flac")
        let file = try B2AudioFixture.makeFile(frames: frames)
        engine.playbackQueue = [current, next]
        engine.currentIndex = 0
        engine.currentTrack = current
        engine.audioFile = file
        engine.duration = 100
        engine.playbackTime = 10
        engine.isPlaying = true
        engine.nextTrack = next
        engine.nextTrackIndex = 1
        engine.nextAudioFile = file
        return (current, next)
    }
}

/// 备份 → 写入淡化设置 → 恢复（与其它套件共用进程级槽锁）。
@MainActor
func withCrossfadeSettings(
    enabled: Bool = true,
    seconds: Double = 4,
    skipSilence: Bool = false,
    _ body: @MainActor () async throws -> Void
) async rethrows {
    await DeleteSettingsSlotGate.shared.lock()
    let defaults = UserDefaults.standard
    let backup = defaults.data(forKey: "DeleteSettings")
    defer {
        if let backup {
            defaults.set(backup, forKey: "DeleteSettings")
        } else {
            defaults.removeObject(forKey: "DeleteSettings")
        }
        DeleteSettingsSlotGate.shared.unlock()
    }
    var settings = DeleteSettings.load()
    settings.crossfadeEnabled = enabled
    settings.crossfadeSeconds = seconds
    settings.skipSilenceEnabled = skipSilence
    settings.save()
    try await body()
}

// MARK: - 资格与武装

@MainActor
@Suite(.serialized)
struct PlayerEngineCrossfadeTests {
    @Test("淡化为关：不武装、不起监控定时器")
    func armRejectedWhenDisabled() async throws {
        try await withCrossfadeSettings(enabled: false) {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible() == false)
            #expect(h.engine.crossfadePhase == .idle)
            #expect(h.timers.intervals.isEmpty)
        }
    }

    @Test("SFB 路由：不武装")
    func armRejectedOnSFB() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.usingSFBEngine = true
            #expect(h.engine.armCrossfadeIfPossible() == false)
            #expect(h.engine.crossfadePhase == .idle)
        }
    }

    @Test("未在播放：不武装")
    func armRejectedWhenNotPlaying() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.isPlaying = false
            #expect(h.engine.armCrossfadeIfPossible() == false)
        }
    }

    @Test("引擎未运行：不武装")
    func armRejectedWhenEngineStopped() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.decks.engineRunning = false
            #expect(h.engine.armCrossfadeIfPossible() == false)
        }
    }

    @Test("下一首未预载：不武装")
    func armRejectedWithoutPreloadedNext() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.nextTrack = nil
            h.engine.nextTrackIndex = nil
            h.engine.nextAudioFile = nil
            #expect(h.engine.armCrossfadeIfPossible() == false)
        }
    }

    @Test("队列已重排（index 指向别的歌）：不武装")
    func armRejectedWhenQueueMovedOn() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.playbackQueue[1] = Track(stableId: "other", title: "other", path: "/tmp/other.flac")
            #expect(h.engine.armCrossfadeIfPossible() == false)
        }
    }

    @Test("剩余不足（淡化窗口为 0）：不武装")
    func armRejectedWithoutFadeWindow() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.duration = 10
            h.engine.playbackTime = 10
            #expect(h.engine.armCrossfadeIfPossible() == false)
        }
    }

    @Test("条件齐备：进入 armed、缓存待切曲目并起 0.2s 监控")
    func armSucceeds() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            let (_, next) = try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())

            #expect(h.engine.crossfadePhase == .armed)
            #expect(h.engine.crossfadePendingTrack?.stableId == next.stableId)
            #expect(h.engine.crossfadePendingIndex == 1)
            #expect(h.engine.crossfadePlan?.actualFadeSeconds == 4)
            #expect(h.timers.intervals == [0.2])
        }
    }

    @Test("已武装时重复调用：幂等，不重复起监控")
    func armIsIdempotentWhenArmed() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())
            #expect(h.engine.armCrossfadeIfPossible())
            #expect(h.timers.intervals == [0.2])
        }
    }

    @Test("淡化进行中：武装请求直接接管（返回 true，不再起监控）")
    func armShortCircuitsWhileFading() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.crossfadeState.handle(.play)
            h.engine.crossfadeState.handle(.ready)
            h.engine.crossfadeState.handle(.trigger)
            #expect(h.engine.crossfadePhase == .fading)
            #expect(h.engine.armCrossfadeIfPossible())
            #expect(h.timers.intervals.isEmpty)
        }
    }

    // MARK: - 取消

    @Test("取消未开淡的武装：回 idle、清待切、停监控")
    func cancelArmedRestoresIdle() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())
            h.engine.cancelArmedCrossfade()

            #expect(h.engine.crossfadePhase == .idle)
            #expect(h.engine.crossfadePendingTrack == nil)
            #expect(h.engine.crossfadePlan == nil)
            #expect(h.engine.crossfadeMonitorTimer == nil)
        }
    }

    @Test("已开淡：cancelArmed 不动状态（由各自调用方显式取消）")
    func cancelArmedIgnoresFading() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.crossfadeState.handle(.play)
            h.engine.crossfadeState.handle(.ready)
            h.engine.crossfadeState.handle(.trigger)
            h.engine.cancelArmedCrossfade()
            #expect(h.engine.crossfadePhase == .fading)
        }
    }

    // MARK: - 触发

    @Test("离曲尾还远：监控 tick 不触发")
    func triggerWaitsForThreshold() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())

            h.engine.checkCrossfadeTrigger()

            #expect(h.engine.crossfadePhase == .armed)
            #expect(h.decks.scheduled.isEmpty)
        }
    }

    @Test("进入触发阈值：在另一 deck 排入曲并起 0.03s 包络 tick")
    func triggerStartsFade() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())

            h.engine.duration = 12
            h.engine.playbackTime = 9
            h.engine.checkCrossfadeTrigger()

            #expect(h.engine.crossfadePhase == .fading)
            #expect(h.engine.crossfadeIncomingDeck == .b)
            #expect(h.decks.scheduled.count == 1)
            #expect(h.decks.scheduled.first?.deck == .b)
            #expect(h.decks.scheduled.first?.startFrame == 0)
            #expect(h.decks.scheduled.first?.frameCount == 441_000)
            #expect(h.decks.log.contains("play:b"))
            #expect(h.decks.gains["b"] == CrossfadeEnvelope.silenceDecibels)
            #expect(h.decks.gains["a"] == 0)
            #expect(h.engine.crossfadeFadeStartedAt == h.clock.now)
            #expect(h.timers.intervals == [0.2, 0.03])
        }
    }

    @Test("入曲起点越界：取消淡化并复位两端增益")
    func triggerRejectsOutOfRangeStart() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())
            h.engine.duration = 12
            h.engine.playbackTime = 9
            h.engine.crossfadePendingStartSeconds = 100 // 100s > 文件长度 10s

            h.engine.checkCrossfadeTrigger()

            #expect(h.engine.crossfadePhase == .idle)
            #expect(h.decks.scheduled.isEmpty)
            #expect(h.decks.gains["a"] == 0)
            #expect(h.decks.gains["b"] == 0)
        }
    }

    // MARK: - 包络 tick

    @Test("进度过 50%：commit 切当前曲目并推送 Now Playing/小组件/历史")
    func tickCommitsAtHalfway() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            let (_, next) = try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())
            h.engine.duration = 12
            h.engine.playbackTime = 9
            h.engine.checkCrossfadeTrigger()

            h.clock.advance(2.4) // 4s 淡化的 60%
            h.engine.crossfadeTick()

            #expect(h.engine.crossfadePhase == .committed)
            #expect(h.engine.crossfadeActiveDeck == .b)
            #expect(h.engine.currentTrack?.stableId == next.stableId)
            #expect(h.engine.currentIndex == 1)
            #expect(h.engine.playbackState == .playing)
            #expect(h.engine.isPlaying)
            #expect(h.telemetry.calls.contains("historyBegan"))
            #expect(h.telemetry.calls.contains("nowPlaying"))
            #expect(h.telemetry.calls.contains("widget"))
        }
    }

    @Test("进度到 100%：停出曲 deck、增益归零、回 idle")
    func tickFinishesAtEnd() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())
            h.engine.duration = 12
            h.engine.playbackTime = 9
            h.engine.checkCrossfadeTrigger()

            h.clock.advance(4)
            h.engine.crossfadeTick()

            #expect(h.engine.crossfadePhase == .idle)
            #expect(h.engine.crossfadePendingTrack == nil)
            #expect(h.decks.log.contains("stop:a"))
            #expect(h.decks.gains["a"] == 0)
            #expect(h.decks.gains["b"] == 0)
        }
    }

    @Test("淡化中点暂停：入曲 deck 停播、回 armed、清计时起点")
    func pauseDuringFadeReturnsToArmed() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            #expect(h.engine.armCrossfadeIfPossible())
            h.engine.duration = 12
            h.engine.playbackTime = 9
            h.engine.checkCrossfadeTrigger()

            h.engine.handlePauseDuringCrossfade()

            #expect(h.engine.crossfadePhase == .armed)
            #expect(h.decks.log.contains("stop:b"))
            #expect(h.decks.gains["a"] == 0)
            #expect(h.decks.gains["b"] == 0)
            #expect(h.engine.crossfadeFadeStartedAt == nil)
        }
    }

    @Test("统一停 deck：两端节点都停、增益归零、activeDeck 回 A")
    func stopAllDecksResetsEverything() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            h.engine.crossfadeActiveDeck = .b

            h.engine.stopAllCrossfadeDecks()

            #expect(h.engine.crossfadeActiveDeck == .a)
            #expect(h.decks.log.filter { $0.hasPrefix("stop:") }.count == 2)
            #expect(h.decks.gains["a"] == 0)
            #expect(h.decks.gains["b"] == 0)
        }
    }

    // MARK: - 手动 next/prev

    @Test("手动切歌：同 index 拒绝")
    func manualRejectsSameIndex() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            let started = await h.engine.attemptManualCrossfade(targetIndex: 0)
            #expect(started == false)
            #expect(h.decks.scheduled.isEmpty)
        }
    }

    @Test("手动切歌：淡化为关时拒绝")
    func manualRejectsWhenDisabled() async throws {
        try await withCrossfadeSettings(enabled: false) {
            let h = B2Harness()
            try h.primeContext()
            let started = await h.engine.attemptManualCrossfade(targetIndex: 1)
            #expect(started == false)
            #expect(h.decks.scheduled.isEmpty)
        }
    }

    @Test("手动切歌：跳过武装直接开 0.4s 淡化")
    func manualStartsShortFade() async throws {
        try await withCrossfadeSettings {
            let h = B2Harness()
            try h.primeContext()
            let started = await h.engine.attemptManualCrossfade(targetIndex: 1)

            #expect(started)
            #expect(h.engine.crossfadePhase == .fading)
            #expect(h.engine.crossfadePlan?.actualFadeSeconds == CrossfadePolicy.manualFadeSeconds)
            #expect(h.decks.scheduled.count == 1)
            #expect(h.timers.intervals == [0.03])
        }
    }
}
