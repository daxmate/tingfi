//
//  PlayerEngineTransportPauseStopTests.swift
//  TingFiTests
//
//  Q7 第二阶段续：pause() / stop() 的执行侧副作用出口（+PlaybackControl+Transport）。
//
//  为什么需要：此前只有 play() 挂在 PlayerEngineDependencies 上；pause/stop 仍直接调
//  PlayHistoryRecorder / Now Playing / 定时器 / savePlayerState() ⇒ 单元测试一调就会写
//  UserDefaults、跨端续播 outbox 与真机 Now Playing（不可在 CI 重复运行）。
//  本批把这三类出口并入 PlaybackTelemetryPublishing 后，pause/stop 可在无音频设备、
//  无持久化副作用的环境里真实执行，并锁住「调用顺序 / 次数 / 幂等 / 降级回退」。
//
//  覆盖面：
//    · 原生暂停：位置采样 → 停表 → 记暂停 → Now Playing/小组件 → 释放后台 → 落库
//    · 幂等：连调两次仍各落库一次（不吞、不重复起播）
//    · SFB 暂停分支（SFBAudioEngineManager 无播放器时安全空转）
//    · CarPlay 降级：SFB 播放器不可用 → 复位标志落原生路径（P1-B 哑播防护）
//    · 停止：按实时位置结算 → 状态复位 → 清 security-scoped → 落库
//    · 停止幂等 / 无曲目 / 暂停态停止取 playbackTime
//
// target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

/// 传输依赖替身：记录调用顺序与位置参数。
@MainActor
private final class PauseStopRecordingDependencies: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackRoutingControlling,
    PlaybackPauseStopPublishing {
    private(set) var calls: [String] = []
    private(set) var pausedPositions: [TimeInterval] = []
    private(set) var endedPositions: [TimeInterval] = []

    var isAudioEngineRunning = false
    var isColdStartPlayPending = false
    /// nowPlayingElapsedTime() 的返回值（区分「实时位置」与 playbackTime 用）。
    var elapsed: TimeInterval = 0

    // MARK: - PlaybackAudioGraphControlling

    func ensureAudioEngineSetup(with _: AVAudioFormat?) { calls.append("ensureEngine") }
    func startAudioEngine() throws { calls.append("startEngine") }
    func stopAllCrossfadeDecks() { calls.append("stopDecks") }
    func scheduleSegment(
        from _: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool { true }
    func playActivePlayerNode() {}

    // MARK: - PlaybackAudioSessionControlling

    func ensureAudioSessionSetup() { calls.append("ensureSession") }
    func activateAudioSession() throws { calls.append("activateSession") }

    // MARK: - PlaybackTelemetryPublishing

    func nowPlayingElapsedTime() -> TimeInterval { elapsed }
    func startPlaybackTimer() { calls.append("startTimer") }
    func stopPlaybackTimer() { calls.append("stopTimer") }
    func recordPlaybackBegan(track _: Track?, at _: TimeInterval) { calls.append("historyBegan") }
    func recordPlaybackPaused(track _: Track?, at position: TimeInterval) {
        calls.append("historyPaused")
        pausedPositions.append(position)
    }
    func recordPlaybackEnded(track _: Track?, at position: TimeInterval) {
        calls.append("historyEnded")
        endedPositions.append(position)
    }
    func savePlayerState() { calls.append("saveState") }
    func updateNowPlayingInfoEnhanced() { calls.append("nowPlaying") }
    func updateWidgetData() { calls.append("widget") }
    func startBackgroundMonitoring() { calls.append("startBackground") }
    func endBackgroundMonitoring() { calls.append("endBackground") }
    func stopSilentPlaybackForPause() { calls.append("stopSilent") }
    func preloadAndScheduleNextIfNeeded() { calls.append("preloadNext") }
    func ensureAudioSessionNotificationsSetup() { calls.append("sessionNotifications") }
    func ensureRemoteCommandsSetup() { calls.append("remoteCommands") }

    // MARK: - PlaybackRoutingControlling

    func ensureColdStartPlayback(reason _: String) { calls.append("ensureColdStart") }
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() { calls.append("playDecoded") }
    func reloadCurrentTrackThenReplay() { calls.append("reload") }
}

@MainActor
@Suite("播放传输 pause / stop（Q7 传输依赖注入）", .serialized)
struct PlayerEngineTransportPauseStopTests {
    private func makeEngine(_ dependencies: PauseStopRecordingDependencies) -> PlayerEngine {
        PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: dependencies,
            audioSession: dependencies,
            telemetry: dependencies,
            routing: dependencies
        ))
    }

    private func makeTrack() -> Track {
        Track(stableId: "pause-stop-test", title: "pause-stop-test", path: "/tmp/pause-stop-test.flac")
    }

    /// 临时 PCM WAV：不碰音频硬件，只做文件读写（CI 模拟器可用）。
    private func makeAudioFile(frames: AVAudioFrameCount) throws -> AVAudioFile {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-pause-stop-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100.0,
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

    /// 原生暂停的固定出口序列（顺序即生产顺序）。
    private let nativePauseSequence = [
        "stopTimer", "historyPaused", "nowPlaying", "widget", "stopSilent", "endBackground", "saveState",
    ]

    // MARK: - 1. 原生暂停

    @Test("pause（原生）：位置采样 → 停表 → 记暂停 → 刷新 Now Playing → 释放后台 → 落库")
    func pauseNativeRecordsTelemetryInOrder() throws {
        let deps = PauseStopRecordingDependencies()
        deps.elapsed = 99
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.audioFile = try makeAudioFile(frames: 44_100)
        engine.playbackTime = 12
        engine.isPlaying = true
        engine.playbackState = .playing

        engine.pause()

        #expect(deps.calls == nativePauseSequence)
        // 引擎未运行 → 位置采样退回冻结的 playbackTime（不读实时渲染位置）。
        #expect(deps.pausedPositions == [12])
        #expect(engine.isPlaying == false)
        #expect(engine.playbackState == .paused)
        #expect(engine.playbackTime == 12)
    }

    @Test("pause 幂等：连调两次仍各落库一次，状态稳定在暂停")
    func pauseTwiceIsCountedTwice() {
        let deps = PauseStopRecordingDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()

        engine.pause()
        engine.pause()

        #expect(deps.calls.count == nativePauseSequence.count * 2)
        #expect(deps.calls.filter { $0 == "saveState" }.count == 2)
        #expect(deps.calls.filter { $0 == "historyPaused" }.count == 2)
        #expect(engine.playbackState == .paused)
    }

    // MARK: - 2. SFB 暂停分支

    @Test("pause（SFB）：SFB 播放器路径停表并记实时位置，保留 SFB 标志")
    func pauseViaSFBRecordsLivePosition() {
        let deps = PauseStopRecordingDependencies()
        deps.elapsed = 33
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.usingSFBEngine = true

        engine.pause()

        #expect(deps.calls == [
            "stopTimer", "stopSilent", "endBackground", "historyPaused", "nowPlaying", "widget",
        ])
        #expect(deps.pausedPositions == [33])
        #expect(engine.isUsingSFBEngine)
        #expect(engine.playbackState == .paused)
    }

    // MARK: - 3. CarPlay 降级（出错路径）

    @Test("pause（CarPlay）：SFB 播放器不可用 → 复位标志落原生路径（不哑播）")
    func pauseFallsBackWhenSFBUnavailableInCarPlay() {
        let deps = PauseStopRecordingDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.usingSFBEngine = true
        let sfbManager = engine.sfbAudioManager
        let originalCarPlay = sfbManager.isCarPlayEnvironment
        sfbManager.isCarPlayEnvironment = true
        defer { sfbManager.isCarPlayEnvironment = originalCarPlay }

        engine.pause()

        #expect(engine.isUsingSFBEngine == false, "必须复位标志，否则后续 play()/seek() 继续哑播")
        #expect(deps.calls == nativePauseSequence)
        #expect(engine.playbackState == .paused)
    }

    // MARK: - 4. 停止

    @Test("stop：按实时位置结算 → 状态复位 → 清 security-scoped → 落库")
    func stopSettlesAtLivePositionAndResetsState() {
        let deps = PauseStopRecordingDependencies()
        deps.elapsed = 41
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.isPlaying = true
        engine.playbackTime = 30
        engine.currentSecurityScopedURL = URL(fileURLWithPath: "/tmp/pause-stop-scoped.mp3")

        engine.stop()

        #expect(deps.calls == [
            "historyEnded", "stopTimer", "stopSilent", "endBackground", "nowPlaying", "saveState",
        ])
        #expect(deps.endedPositions == [41], "播放中停止取实时渲染位置，不取前台定时器可能过期的 playbackTime")
        #expect(engine.isPlaying == false)
        #expect(engine.playbackState == .stopped)
        #expect(engine.playbackTime == 0)
        #expect(engine.currentSecurityScopedURL == nil)
    }

    @Test("stop（暂停态）：结算位置取 playbackTime")
    func stopWhilePausedUsesFrozenPosition() {
        let deps = PauseStopRecordingDependencies()
        deps.elapsed = 41
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.isPlaying = false
        engine.playbackTime = 17

        engine.stop()

        #expect(deps.endedPositions == [17])
    }

    @Test("stop 幂等：连调两次状态仍为停止，落库两次")
    func stopTwiceIsIdempotent() {
        let deps = PauseStopRecordingDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.playbackState = .playing

        engine.stop()
        engine.stop()

        #expect(deps.calls.filter { $0 == "historyEnded" }.count == 2)
        #expect(deps.calls.filter { $0 == "saveState" }.count == 2)
        #expect(engine.playbackState == .stopped)
        #expect(engine.playbackTime == 0)
    }

    @Test("stop（无当前曲目）：仍走同一出口序列，不崩")
    func stopWithoutTrackStillRunsExits() {
        let deps = PauseStopRecordingDependencies()
        let engine = makeEngine(deps)

        engine.stop()

        #expect(deps.calls == [
            "historyEnded", "stopTimer", "stopSilent", "endBackground", "nowPlaying", "saveState",
        ])
        #expect(engine.playbackState == .stopped)
    }
}
