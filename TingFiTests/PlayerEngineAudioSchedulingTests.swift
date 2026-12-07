//
//  PlayerEngineAudioSchedulingTests.swift
//  TingFiTests
//
//  Q7 第二阶段 B2：gapless 排段 / 预载 / 曲终判定（PlayerEngine+AudioScheduling）
//  的分支回归。
//
//  与交叉淡化同一套替身（B2FakeDecks / B2FakeTimers / B2FakeTelemetry，见
//  PlayerEngineCrossfadeTests.swift）：排段落到哪个 deck、后台检查定时器间隔、
//  提升下一首后的引擎状态与历史结算都在无音频设备的环境里真实执行。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

@MainActor
@Suite(.serialized)
struct PlayerEngineAudioSchedulingTests {
    private func track(_ id: String) -> Track {
        Track(stableId: id, title: id, path: "/tmp/\(id).flac")
    }

    // MARK: - scheduleSegment

    @Test("引擎未运行：拒绝排段（不碰 deck）")
    func scheduleRejectsStoppedEngine() throws {
        let h = B2Harness()
        let file = try B2AudioFixture.makeFile(frames: 44_100)
        h.decks.engineRunning = false

        #expect(h.engine.scheduleSegment(from: 0, file: file) == false)
        #expect(h.decks.scheduled.isEmpty)
    }

    @Test("起点越界 / 无剩余帧：拒绝排段")
    func scheduleRejectsInvalidFrames() throws {
        let h = B2Harness()
        let file = try B2AudioFixture.makeFile(frames: 44_100)

        #expect(h.engine.scheduleSegment(from: -1, file: file) == false)
        #expect(h.engine.scheduleSegment(from: file.length, file: file) == false)
        #expect(h.decks.scheduled.isEmpty)
    }

    @Test("排段成功：按剩余帧排到当前 deck 并起 0.5s 后台曲终检查")
    func scheduleSchedulesRemainder() throws {
        let h = B2Harness()
        let file = try B2AudioFixture.makeFile(frames: 44_100)

        #expect(h.engine.scheduleSegment(from: 1_000, file: file))

        #expect(h.decks.scheduled.count == 1)
        #expect(h.decks.scheduled.first?.deck == .a)
        #expect(h.decks.scheduled.first?.startFrame == 1_000)
        #expect(h.decks.scheduled.first?.frameCount == 43_100)
        #expect(h.timers.intervals == [0.5])
        h.engine.endBackgroundMonitoring()
    }

    @Test("排段跟随当前出声 deck（commit 后为 B）")
    func scheduleUsesActiveDeck() throws {
        let h = B2Harness()
        let file = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.crossfadeActiveDeck = .b

        #expect(h.engine.scheduleSegment(from: 0, file: file))
        #expect(h.decks.scheduled.first?.deck == .b)
        h.engine.endBackgroundMonitoring()
    }

    // MARK: - 后台监控

    @Test("后台监控：重复启动重建 0.5s 定时器，结束即失效")
    func backgroundMonitoringLifecycle() {
        let h = B2Harness()

        h.engine.startBackgroundMonitoring()
        h.engine.startBackgroundMonitoring()
        #expect(h.timers.intervals == [0.5, 0.5])
        #expect(h.engine.backgroundCheckTimer != nil)

        h.engine.endBackgroundMonitoring()
        #expect(h.engine.backgroundCheckTimer == nil)
    }

    // MARK: - gapless 排段

    @Test("gapless：已排过则跳过")
    func gaplessSkipsWhenAlreadyScheduled() throws {
        let h = B2Harness()
        let file = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.audioFile = file
        h.engine.nextAudioFile = file
        h.engine.nextTrack = track("next")
        h.engine.nextTrackIndex = 1
        h.engine.isPlaying = true
        h.engine.gaplessScheduled = true

        h.engine.scheduleGaplessNextIfPossible()

        #expect(h.decks.scheduled.isEmpty)
    }

    @Test("gapless：格式不一致不预排（走普通切换）")
    func gaplessSkipsOnFormatMismatch() throws {
        let h = B2Harness()
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100, sampleRate: 44_100)
        h.engine.nextAudioFile = try B2AudioFixture.makeFile(frames: 48_000, sampleRate: 48_000)
        h.engine.nextTrack = track("next")
        h.engine.nextTrackIndex = 1
        h.engine.isPlaying = true

        h.engine.scheduleGaplessNextIfPossible()

        #expect(h.decks.scheduled.isEmpty)
        #expect(h.engine.gaplessScheduled == false)
    }

    @Test("gapless：同格式排入下一首并记接续时间线")
    func gaplessSchedulesNext() throws {
        let h = B2Harness()
        let file = try B2AudioFixture.makeFile(frames: 441_000)
        h.engine.audioFile = file
        h.engine.nextAudioFile = file
        h.engine.nextTrack = track("next")
        h.engine.nextTrackIndex = 1
        h.engine.isPlaying = true
        h.engine.seekTimeOffset = 2
        h.engine.nodeTimelineStartSampleTime = 0

        h.engine.scheduleGaplessNextIfPossible()

        #expect(h.decks.scheduled.count == 1)
        #expect(h.decks.scheduled.first?.startFrame == 0)
        #expect(h.decks.scheduled.first?.frameCount == 441_000)
        #expect(h.engine.gaplessScheduled)
        // 起点帧 2s → 剩余 352_800 帧，接在节点已有时间线之后。
        #expect(h.engine.nextTimelineStartSampleTime == 352_800)
        h.engine.endBackgroundMonitoring()
    }

    // MARK: - 提升下一首

    @Test("提升：淡化进行中不提升")
    func promoteRejectedDuringCrossfade() throws {
        let h = B2Harness()
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.nextAudioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.nextTrack = track("next")
        h.engine.nextTrackIndex = 1
        h.engine.gaplessScheduled = true
        h.engine.crossfadeState.handle(.play)
        h.engine.crossfadeState.handle(.ready)

        #expect(h.engine.promoteGaplessNextIfAvailable() == false)
        #expect(h.engine.gaplessScheduled)
    }

    @Test("提升：队列已重排（index 指向别的歌）→ 拒绝并清陈旧状态")
    func promoteRejectsStaleQueue() throws {
        let h = B2Harness()
        let current = track("current")
        h.engine.playbackQueue = [current, track("someone-else")]
        h.engine.currentIndex = 0
        h.engine.currentTrack = current
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.nextAudioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.nextTrack = track("stale-next")
        h.engine.nextTrackIndex = 1
        h.engine.gaplessScheduled = true
        h.engine.isPlaying = true

        #expect(h.engine.promoteGaplessNextIfAvailable() == false)
        #expect(h.engine.nextTrack == nil)
        #expect(h.engine.nextAudioFile == nil)
        #expect(h.engine.gaplessScheduled == false)
    }

    @Test("提升：切到预排下一首并结算上一首历史")
    func promoteAdvancesToPreloadedNext() throws {
        let h = B2Harness()
        let current = track("current")
        let next = track("next")
        let file = try B2AudioFixture.makeFile(frames: 441_000)
        h.engine.playbackQueue = [current, next]
        h.engine.currentIndex = 0
        h.engine.currentTrack = current
        h.engine.audioFile = file
        h.engine.duration = 100
        h.engine.playbackTime = 5
        h.engine.nextAudioFile = file
        h.engine.nextTrack = next
        h.engine.nextTrackIndex = 1
        h.engine.gaplessScheduled = true
        h.engine.nextTimelineStartSampleTime = 441_000
        h.engine.nodeTimelineStartSampleTime = 0
        h.engine.isPlaying = true

        #expect(h.engine.promoteGaplessNextIfAvailable())

        #expect(h.engine.currentIndex == 1)
        #expect(h.engine.currentTrack?.stableId == next.stableId)
        #expect(h.engine.audioFile?.length == file.length)
        #expect(h.engine.duration == 10)
        #expect(h.engine.seekTimeOffset == 0)
        #expect(h.engine.playbackState == .playing)
        #expect(h.engine.isPlaying)
        #expect(h.engine.nextTrack == nil)
        #expect(h.engine.nextAudioFile == nil)
        #expect(h.engine.nextTimelineStartSampleTime == nil)
        #expect(h.engine.gaplessScheduled == false)
        #expect(h.telemetry.calls.contains("historyEnded"))
        #expect(h.telemetry.calls.contains("historyBegan"))
        #expect(h.telemetry.calls.contains("nowPlaying"))
        #expect(h.telemetry.calls.contains("widget"))
        h.engine.endBackgroundMonitoring()
    }

    // MARK: - 排段完成回调

    @Test("完成回调：非当前 deck 直接忽略")
    func segmentFinishedIgnoresOtherDeck() async {
        let h = B2Harness()
        h.engine.crossfadeActiveDeck = .a

        await h.engine.handleScheduledSegmentFinished(
            generation: h.engine.scheduleGeneration.current,
            trackStableId: nil,
            trackIndex: nil,
            deck: .b
        )

        #expect(h.telemetry.calls.isEmpty)
    }

    @Test("完成回调：旧代次 / 非播放中 / 曲目不符都忽略")
    func segmentFinishedIgnoresStaleOrForeign() async throws {
        let h = B2Harness()
        let current = track("current")
        h.engine.currentTrack = current
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.isPlaying = true
        let stale = h.engine.scheduleGeneration.current
        h.engine.scheduleGeneration.begin()

        await h.engine.handleScheduledSegmentFinished(
            generation: stale,
            trackStableId: current.stableId,
            trackIndex: 0,
            deck: .a
        )
        #expect(h.telemetry.calls.isEmpty)

        await h.engine.handleScheduledSegmentFinished(
            generation: h.engine.scheduleGeneration.current,
            trackStableId: "someone-else",
            trackIndex: 0,
            deck: .a
        )
        #expect(h.telemetry.calls.isEmpty)

        h.engine.isPlaying = false
        await h.engine.handleScheduledSegmentFinished(
            generation: h.engine.scheduleGeneration.current,
            trackStableId: current.stableId,
            trackIndex: 0,
            deck: .a
        )
        #expect(h.telemetry.calls.isEmpty)
    }

    @Test("完成回调：可提升时无缝接续（不进入普通曲终推进）")
    func segmentFinishedPromotesGaplessNext() async throws {
        let h = B2Harness()
        let current = track("current")
        let next = track("next")
        let file = try B2AudioFixture.makeFile(frames: 441_000)
        h.engine.playbackQueue = [current, next]
        h.engine.currentIndex = 0
        h.engine.currentTrack = current
        h.engine.audioFile = file
        h.engine.duration = 100
        h.engine.playbackTime = 5
        h.engine.nextAudioFile = file
        h.engine.nextTrack = next
        h.engine.nextTrackIndex = 1
        h.engine.gaplessScheduled = true
        h.engine.nextTimelineStartSampleTime = 441_000
        h.engine.isPlaying = true

        await h.engine.handleScheduledSegmentFinished(
            generation: h.engine.scheduleGeneration.current,
            trackStableId: current.stableId,
            trackIndex: 0,
            deck: .a
        )

        #expect(h.engine.currentIndex == 1)
        #expect(h.engine.currentTrack?.stableId == next.stableId)
        h.engine.endBackgroundMonitoring()
    }

    // MARK: - 曲终判定

    @Test("曲终检查：未在播放直接返回")
    func checkEndedReturnsWhenNotPlaying() async {
        let h = B2Harness()
        h.engine.isPlaying = false

        await h.engine.checkIfTrackEnded()

        #expect(h.telemetry.calls.isEmpty)
    }

    @Test("曲终检查：SFB 路由不做原生节点判定")
    func checkEndedReturnsOnSFB() async throws {
        let h = B2Harness()
        h.engine.isPlaying = true
        h.engine.usingSFBEngine = true
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)

        await h.engine.checkIfTrackEnded()

        #expect(h.telemetry.calls.isEmpty)
    }

    @Test("曲终检查：位置到达末尾 → 推进到队列末尾并停播")
    func checkEndedStopsAtQueueEnd() async throws {
        let h = B2Harness()
        let only = track("only")
        h.engine.playbackQueue = [only]
        h.engine.currentIndex = 0
        h.engine.currentTrack = only
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.duration = 1
        h.engine.playbackTime = 1
        h.engine.isPlaying = true

        await h.engine.checkIfTrackEnded()

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .stopped)
        #expect(h.telemetry.calls.contains("historyEnded"))
    }

    @Test("节点采样时间：未挂载节点返回 nil（不抛 ObjC 异常）")
    func currentNodeSampleTimeIsNilWhenDetached() {
        let h = B2Harness()
        #expect(h.engine.currentNodeSampleTime() == nil)
        #expect(h.decks.activeDeckSampleTime() == nil)
    }

    // MARK: - 曲终推进

    @Test("曲终推进：载入中直接返回")
    func trackEndReturnsWhileLoading() async {
        let h = B2Harness()
        h.engine.isLoadingTrack = true

        await h.engine.handleTrackEnd()

        #expect(h.telemetry.calls.isEmpty)
    }

    @Test("曲终推进：淡化中不推进队列")
    func trackEndReturnsDuringCrossfade() async {
        let h = B2Harness()
        h.engine.crossfadeState.handle(.play)
        h.engine.crossfadeState.handle(.ready)

        await h.engine.handleTrackEnd()

        #expect(h.telemetry.calls.isEmpty)
    }

    @Test("曲终：睡眠定时拦截 → 停在曲尾不续播")
    func trackEndHonorsSleepTimerInterceptor() async throws {
        let h = B2Harness()
        try h.primeContext()
        h.engine.sleepTimerTrackEndInterceptor = { true }

        await h.engine.handleTrackEnd()

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
        #expect(h.telemetry.calls.contains("historyPaused"))
        h.engine.endBackgroundMonitoring()
    }

    // MARK: - 预载前置

    @Test("预载：SFB 路由不预排")
    func preloadSkipsOnSFB() throws {
        let h = B2Harness()
        h.engine.usingSFBEngine = true
        h.engine.isPlaying = true
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.playbackQueue = [track("a"), track("b")]
        h.engine.currentIndex = 0

        h.engine.preloadAndScheduleNextIfNeeded()

        #expect(h.engine.nextTrack == nil)
        #expect(h.engine.isPreloadingNext == false)
    }

    @Test("预载：队列末尾（未开重复）不预排")
    func preloadSkipsAtQueueEnd() throws {
        let h = B2Harness()
        h.engine.isPlaying = true
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.playbackQueue = [track("only")]
        h.engine.currentIndex = 0
        h.engine.isRepeating = false

        h.engine.preloadAndScheduleNextIfNeeded()

        #expect(h.engine.nextTrack == nil)
        #expect(h.engine.isPreloadingNext == false)
    }
}
