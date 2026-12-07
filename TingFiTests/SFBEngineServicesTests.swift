//
//  SFBEngineServicesTests.swift
//  TingFiTests
//
//  Q7-2 B5：SFBAudioEngineManager 家族（SFB 外壳）的副作用出口与分支回归。
//
//  为什么需要：SFB 分支直接构造 AudioPlayer、读曲目元数据、建解码器、操作
//  AVAudioSession、起 Timer、sleep —— CI 既没有真实解码器也不该碰音频设备。
//  B5 把这些出口收进 SFBEngineDependencies，这里用同步替身驱动每条分支，
//  只断言「走到了哪个出口 + 管理器状态」，不复制实现。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing
@testable import TingFi

// MARK: - 替身

private enum B5TestError: Error {
    case injected
}

@MainActor
private final class B5FakePlayer: SFBAudioPlayerControlling {
    var isPlaying = false
    var currentTime: TimeInterval?
    var queueIsEmpty = true
    var playError: (any Error)?
    var seekFrameResult = true
    var seekTimeResult = true
    var gaplessCompatible = true

    private(set) var resumeCount = 0
    private(set) var playedMedia: [SFBProbedMedia] = []
    private(set) var enqueuedMedia: [SFBProbedMedia] = []
    private(set) var pauseCount = 0
    private(set) var stopCount = 0
    private(set) var clearCount = 0
    private(set) var seekFrames: [AVAudioFramePosition] = []
    private(set) var seekTimes: [TimeInterval] = []

    func play() throws {
        if let playError { throw playError }
        resumeCount += 1
        isPlaying = true
    }

    func play(_ media: SFBProbedMedia) throws {
        if let playError { throw playError }
        playedMedia.append(media)
        isPlaying = true
    }

    @discardableResult func pause() -> Bool {
        pauseCount += 1
        isPlaying = false
        return true
    }

    func stop() {
        stopCount += 1
        isPlaying = false
        currentTime = 0
    }

    func seek(frame: AVAudioFramePosition) -> Bool {
        seekFrames.append(frame)
        return seekFrameResult
    }

    func seek(time: TimeInterval) -> Bool {
        seekTimes.append(time)
        return seekTimeResult
    }

    func enqueue(_ media: SFBProbedMedia) throws {
        enqueuedMedia.append(media)
    }

    func clearQueue() {
        clearCount += 1
    }

    func formatWillBeGaplessIfEnqueued(_: AVAudioFormat) -> Bool {
        gaplessCompatible
    }
}

@MainActor
private final class B5FakeProber: SFBMediaProbing {
    var media: SFBProbedMedia?
    var error: (any Error)?
    var onProbe: (@MainActor () -> Void)?
    private(set) var requests: [(url: URL, enableDoP: Bool)] = []

    func probe(url: URL, enableDoP: Bool) async throws -> SFBProbedMedia? {
        requests.append((url, enableDoP))
        onProbe?()
        if let error { throw error }
        return media
    }
}

@MainActor
private final class B5FakeTimers: PlaybackTimerScheduling {
    private(set) var intervals: [TimeInterval] = []
    var fire: (@Sendable @MainActor () -> Void)?

    func scheduleRepeating(interval: TimeInterval, fire: @escaping @Sendable @MainActor () -> Void) -> Timer {
        intervals.append(interval)
        self.fire = fire
        return Timer()
    }
}

private final class B5FakeWork: PlaybackWorkScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var sleepsStorage: [Int] = []

    var sleeps: [Int] { lock.withLock { sleepsStorage } }

    func runOffMain(_ work: @escaping @Sendable () -> Void) async {
        work()
    }

    func sleep(milliseconds: Int) async throws {
        lock.withLock { sleepsStorage.append(milliseconds) }
    }
}

/// 会话替身：记录调用名（前缀匹配注入失败）；setPreferredSampleRate 成功即同步当前采样率。
private final class B5FakeSession: SFBDecoderAudioSessionControlling, @unchecked Sendable {
    var category: AVAudioSession.Category = .playback
    var mode: AVAudioSession.Mode = .default
    var sampleRate: Double = 48_000
    var isOtherAudioPlaying = false
    var ioBufferDuration: TimeInterval = 0.01
    var routeOutputPortTypes: [AVAudioSession.Port] = [.builtInSpeaker]
    var routeOutputs: [SFBAudioRoutePort] = []
    var routeInputs: [SFBAudioRoutePort] = []
    var failingCall: String?
    /// 首个 setActive(true) 失败（验证「重激活失败 → 回落 options:[]」）。
    var failFirstActivation = false
    private var activationAttempts = 0

    private let lock = NSLock()
    private var callsStorage: [String] = []

    var calls: [String] { lock.withLock { callsStorage } }

    private func record(_ call: String) throws {
        lock.withLock { callsStorage.append(call) }
        if let failingCall, call.hasPrefix(failingCall) {
            throw B5TestError.injected
        }
    }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options _: AVAudioSession.CategoryOptions
    ) throws {
        try record("setCategory")
    }

    func setActive(_ active: Bool, options _: AVAudioSession.SetActiveOptions) throws {
        if active {
            activationAttempts += 1
            if failFirstActivation, activationAttempts == 1 {
                throw B5TestError.injected
            }
        }
        try record("setActive:\(active)")
    }

    func setPreferredIOBufferDuration(_ duration: TimeInterval) throws {
        try record("setPreferredIOBufferDuration:\(duration)")
    }

    func setPreferredSampleRate(_ rate: Double) throws {
        try record("setPreferredSampleRate:\(rate)")
        sampleRate = rate
    }
}

private final class B5Counter {
    var value = 0
}

// MARK: - 组装

@MainActor
private final class B5Harness {
    let player: B5FakePlayer
    let prober: B5FakeProber
    let timers: B5FakeTimers
    let work: B5FakeWork
    let session: B5FakeSession
    let constructions: B5Counter
    let manager: SFBAudioEngineManager

    init(providesPlayer: Bool = true) {
        let player = B5FakePlayer()
        let prober = B5FakeProber()
        let timers = B5FakeTimers()
        let work = B5FakeWork()
        let session = B5FakeSession()
        let counter = B5Counter()
        self.player = player
        self.prober = prober
        self.timers = timers
        self.work = work
        self.session = session
        constructions = counter
        manager = SFBAudioEngineManager(dependencies: SFBEngineDependencies(
            makePlayer: {
                counter.value += 1
                return providesPlayer ? player : nil
            },
            mediaProber: prober,
            timers: timers,
            audioSession: session,
            work: work
        ))
        manager.setupAudioPlayer()
    }

    func media(
        url: URL = URL(fileURLWithPath: "/tmp/b5-track.flac"),
        duration: TimeInterval = 120,
        trackSampleRate: Double = 44_100,
        trackFrameLength: Int64 = 0,
        processingRate: Double = 44_100,
        channels: AVAudioChannelCount = 2,
        sourceRate: Double = 44_100,
        sourceChannels: AVAudioChannelCount = 2,
        decoderLength: Int64 = 5_292_000,
        openError: (any Error)? = nil
    ) -> SFBProbedMedia {
        SFBProbedMedia(
            track: nil,
            url: url,
            trackDuration: duration,
            trackSampleRate: trackSampleRate,
            trackFrameLength: trackFrameLength,
            processingFormat: AVAudioFormat(standardFormatWithSampleRate: processingRate, channels: channels)!,
            sourceFormat: AVAudioFormat(standardFormatWithSampleRate: sourceRate, channels: sourceChannels)!,
            decoderLength: decoderLength,
            decoderOpenError: openError,
            decoder: nil
        )
    }
}

private func b5Error(_ error: any Error) -> NSError {
    error as NSError
}

// MARK: - 分支回归

@MainActor
@Suite("SFBEngineServices B5")
struct SFBEngineServicesTests {
    private let flacURL = URL(fileURLWithPath: "/tmp/b5-track.flac")
    private let dsdURL = URL(fileURLWithPath: "/tmp/b5-track.dsf")

    // MARK: 格式路由

    @Test func canHandleRoutesOnlyNonNativeFormats() {
        #expect(SFBAudioEngineManager.canHandle(url: URL(fileURLWithPath: "/a.ogg")))
        #expect(SFBAudioEngineManager.canHandle(url: URL(fileURLWithPath: "/a.opus")))
        #expect(SFBAudioEngineManager.canHandle(url: dsdURL))
        #expect(!SFBAudioEngineManager.canHandle(url: flacURL))
        #expect(!SFBAudioEngineManager.canHandle(url: URL(fileURLWithPath: "/a.wav")))
        #expect(!SFBAudioEngineManager.canHandle(url: URL(fileURLWithPath: "/a.mp3")))
        #expect(!SFBAudioEngineManager.canHandle(url: URL(fileURLWithPath: "/a.m4a")))
        #expect(!SFBAudioEngineManager.canHandle(url: URL(fileURLWithPath: "/a.aac")))
    }

    // MARK: 播放面构造

    @Test func setupAudioPlayerUsesInjectedFactoryOnce() {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.setupAudioPlayer()
        #expect(harness.constructions.value == 1)
        #expect(harness.manager.playerServices != nil)
    }

    @Test func resetAudioPlayerRebuildsInjectedPlayer() {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.resetAudioPlayer()
        #expect(harness.constructions.value == 2)
        #expect(harness.player.stopCount == 1)
    }

    // MARK: loadAndPlay

    @Test func loadAndPlayRejectsCarPlay() async {
        let harness = B5Harness()
        harness.manager.isCarPlayEnvironment = true
        do {
            try await harness.manager.loadAndPlay(url: flacURL)
            Issue.record("CarPlay 环境必须拒绝 SFB 载入")
        } catch {
            #expect(b5Error(error).code == -1)
            #expect(b5Error(error).domain == "SFBAudioEngine")
        }
        #expect(harness.prober.requests.isEmpty)
    }

    @Test func loadAndPlayFailsWhenPlayerUnavailable() async {
        let harness = B5Harness(providesPlayer: false)
        do {
            try await harness.manager.loadAndPlay(url: flacURL)
            Issue.record("没有播放面必须抛错")
        } catch {
            #expect(b5Error(error).code == -1)
            #expect((b5Error(error).userInfo[NSLocalizedDescriptionKey] as? String)?
                .contains("initialization failed") == true)
        }
    }

    @Test func loadAndPlayFailsWhenProbeFindsNoDecoder() async {
        let harness = B5Harness()
        harness.prober.media = nil
        do {
            try await harness.manager.loadAndPlay(url: flacURL)
            Issue.record("没有解码器必须抛错")
        } catch {
            #expect(b5Error(error).domain == "SFBAudioEngineManager")
            #expect(b5Error(error).code == 1)
        }
        #expect(harness.player.playedMedia.isEmpty)
    }

    @Test func loadAndPlayPropagatesProbeError() async {
        let harness = B5Harness()
        harness.prober.error = B5TestError.injected
        do {
            try await harness.manager.loadAndPlay(url: flacURL)
            Issue.record("探测抛错必须原样上抛")
        } catch {
            #expect(error is B5TestError)
        }
    }

    @Test func loadAndPlayPlaysProbedMedia() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media(
            duration: 90,
            trackSampleRate: 96_000,
            processingRate: 96_000,
            decoderLength: 960_000
        )
        try await harness.manager.loadAndPlay(url: flacURL)

        #expect(harness.prober.requests.count == 1)
        #expect(harness.prober.requests.first?.enableDoP == false)
        #expect(harness.player.playedMedia.count == 1)
        #expect(harness.manager.isPlaying)
        #expect(harness.manager.currentTime == 0)
        #expect(harness.manager.duration == 90)
        #expect(harness.manager.decoderSampleRate == 96_000)
        #expect(harness.manager.decoderFrameLength == 960_000)
        #expect(harness.manager.probedTrackSampleRate == 96_000)
        #expect(harness.manager.probedTrackURL == flacURL)
        #expect(harness.timers.intervals == [0.1])
    }

    @Test func loadAndPlayContinuesAfterDecoderOpenFailure() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media(openError: B5TestError.injected)
        try await harness.manager.loadAndPlay(url: flacURL)
        #expect(harness.manager.isPlaying)
        #expect(harness.player.playedMedia.count == 1)
    }

    @Test func loadAndPlayFallsBackToDefaultSampleRate() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media(processingRate: 0, sourceRate: 0)
        try await harness.manager.loadAndPlay(url: flacURL)
        #expect(harness.manager.decoderSampleRate == 48_000)
    }

    @Test func loadAndPlayDerivesDurationFromDecoder() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media(
            duration: 0,
            processingRate: 48_000,
            decoderLength: 96_000
        )
        try await harness.manager.loadAndPlay(url: flacURL)
        #expect(harness.manager.duration == 2)
    }

    @Test func loadAndPlayResetsPlayerForDSD() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media(url: dsdURL, processingRate: 2_822_400)
        try await harness.manager.loadAndPlay(url: dsdURL)
        #expect(harness.constructions.value == 2)
        #expect(harness.prober.requests.first?.enableDoP == false)
        #expect(harness.manager.isPlaying)
    }

    @Test func loadAndPlayStopsExistingPlaybackBeforeRestart() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media()
        harness.prober.onProbe = { harness.player.isPlaying = true }
        try await harness.manager.loadAndPlay(url: flacURL)
        #expect(harness.player.stopCount >= 2)
        #expect(harness.work.sleeps == [100])
    }

    @Test func loadAndPlayThrowsWhenPlayFails() async {
        let harness = B5Harness()
        harness.prober.media = harness.media()
        harness.player.playError = B5TestError.injected
        do {
            try await harness.manager.loadAndPlay(url: flacURL)
            Issue.record("播放失败必须上抛")
        } catch {
            #expect(error is B5TestError)
            #expect(!harness.manager.isPlaying)
        }
    }

    // MARK: play / pause / stop

    @Test func playReactivatesSessionAndResumes() throws {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        try harness.manager.play()
        #expect(harness.session.calls.contains("setActive:true"))
        #expect(harness.player.resumeCount == 1)
        #expect(harness.manager.isPlaying)
        #expect(harness.timers.intervals == [0.1])
    }

    @Test func playContinuesWhenSessionReactivationFails() throws {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.session.failingCall = "setActive"
        try harness.manager.play()
        #expect(harness.player.resumeCount == 1)
        #expect(harness.manager.isPlaying)
    }

    @Test func playWithoutPlayerThrows() {
        let harness = B5Harness(providesPlayer: false)
        do {
            try harness.manager.play()
            Issue.record("没有播放面必须抛错")
        } catch {
            #expect(b5Error(error).code == 3)
        }
    }

    @Test func pauseStopsStateAndTimer() {
        let harness = B5Harness()
        harness.manager.isPlaying = true
        harness.manager.pause()
        #expect(harness.player.pauseCount == 1)
        #expect(!harness.manager.isPlaying)
    }

    @Test func interruptionPauseUsesPlayerPause() {
        let harness = B5Harness()
        harness.manager.isPlaying = true
        harness.manager.stopEngineForInterruption()
        #expect(harness.player.pauseCount == 1)
        #expect(!harness.manager.isPlaying)
    }

    @Test func stopClearsProbedState() async throws {
        let harness = B5Harness()
        harness.prober.media = harness.media()
        try await harness.manager.loadAndPlay(url: flacURL)
        harness.manager.stop()
        #expect(harness.player.stopCount >= 2)
        #expect(!harness.manager.isPlaying)
        #expect(harness.manager.currentTime == 0)
        #expect(harness.manager.probedTrackURL == nil)
        #expect(harness.manager.probedTrackSampleRate == 0)
        #expect(harness.manager.decoderFrameLength == 0)
    }

    // MARK: seek

    @Test func seekWithoutPlayerThrows() {
        let harness = B5Harness(providesPlayer: false)
        do {
            try harness.manager.seek(to: 5)
            Issue.record("没有播放面必须抛错")
        } catch {
            #expect(b5Error(error).code == 4)
        }
    }

    @Test func seekDSDUsesTimeOnly() throws {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.probedTrackURL = dsdURL
        harness.manager.duration = 60
        try harness.manager.seek(to: 5)
        #expect(harness.player.seekTimes == [5])
        #expect(harness.player.seekFrames.isEmpty)
        #expect(harness.manager.currentTime == 5)
    }

    @Test func seekDSDFailureThrows() {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.probedTrackURL = dsdURL
        harness.player.seekTimeResult = false
        do {
            try harness.manager.seek(to: 5)
            Issue.record("DSD seek 失败必须抛错")
        } catch {
            #expect(b5Error(error).code == 5)
        }
    }

    @Test func seekUsesFrameThenTime() throws {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.probedTrackURL = flacURL
        harness.manager.probedTrackSampleRate = 44_100
        harness.manager.probedTrackFrameLength = 4_410_000
        harness.manager.duration = 100
        try harness.manager.seek(to: 10)
        #expect(harness.player.seekFrames == [441_000])
        #expect(harness.player.seekTimes.isEmpty)
        #expect(harness.manager.currentTime == 10)
    }

    @Test func seekFallsBackToTimeWhenFrameFails() throws {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.probedTrackURL = flacURL
        harness.manager.probedTrackSampleRate = 44_100
        harness.manager.probedTrackFrameLength = 4_410_000
        harness.manager.duration = 100
        harness.player.seekFrameResult = false
        try harness.manager.seek(to: 10)
        #expect(harness.player.seekFrames == [441_000])
        #expect(harness.player.seekTimes == [10])
        #expect(harness.manager.currentTime == 10)
    }

    @Test func seekThrowsWhenBothStrategiesFail() {
        let harness = B5Harness()
        harness.manager.setupAudioPlayer()
        harness.manager.probedTrackURL = flacURL
        harness.manager.probedTrackSampleRate = 44_100
        harness.manager.probedTrackFrameLength = 4_410_000
        harness.manager.duration = 100
        harness.player.seekFrameResult = false
        harness.player.seekTimeResult = false
        do {
            try harness.manager.seek(to: 10)
            Issue.record("两种 seek 都失败必须抛错")
        } catch {
            #expect(b5Error(error).code == 5)
        }
    }

    @Test func seekWithoutFormatInfoUsesTimeSeekThenReportsUnavailable() {
        let harness = B5Harness()
        harness.manager.probedTrackURL = flacURL
        // 原实现的既有语义：无格式信息时仍做真实 time seek 并落位置，但随后固定抛 code 5
        // （"AudioPlayer unavailable for seeking"）——注入化不改这条行为。
        do {
            try harness.manager.seek(to: 7)
            Issue.record("无格式信息的 seek 沿用原实现的 code 5")
        } catch {
            #expect(b5Error(error).code == 5)
        }
        #expect(harness.player.seekTimes == [7])
        #expect(harness.manager.currentTime == 7)
    }

    // MARK: 进度推进

    @Test func updatePlaybackPositionUsesPlayerClock() {
        let harness = B5Harness()
        harness.manager.isPlaying = true
        harness.manager.duration = 100
        harness.player.currentTime = 12.5
        harness.manager.updatePlaybackPosition()
        #expect(harness.manager.currentTime == 12.5)
    }

    @Test func updatePlaybackPositionNudgesWithoutSnapshot() {
        let harness = B5Harness()
        harness.manager.isPlaying = true
        harness.manager.duration = 100
        harness.player.currentTime = nil
        harness.manager.updatePlaybackPosition()
        #expect(abs(harness.manager.currentTime - 0.1) < 0.0001)
    }

    @Test func updatePlaybackPositionClampsAndEndsTrack() {
        let harness = B5Harness()
        harness.manager.isPlaying = true
        harness.manager.duration = 100
        harness.player.currentTime = 400
        harness.manager.updatePlaybackPosition()
        #expect(harness.manager.currentTime == 100)
        #expect(!harness.manager.isPlaying)
    }

    @Test func updatePlaybackPositionKeepsPlayingWhenGaplessQueued() {
        let harness = B5Harness()
        harness.manager.isPlaying = true
        harness.manager.duration = 100
        harness.player.currentTime = 100
        harness.player.queueIsEmpty = false
        harness.manager.updatePlaybackPosition()
        #expect(harness.manager.isPlaying)
        #expect(harness.manager.currentTime == 100)
        #expect(harness.manager.hasQueuedGaplessNext)
    }

    @Test func updatePlaybackPositionIgnoresPausedState() {
        let harness = B5Harness()
        harness.manager.isPlaying = false
        harness.manager.duration = 100
        harness.player.currentTime = 50
        harness.manager.updatePlaybackPosition()
        #expect(harness.manager.currentTime == 0)
    }

    // MARK: DSD 会话配置

    @Test func decoderSessionSkipsUnchangedSampleRate() throws {
        let harness = B5Harness()
        harness.manager.lastConfiguredSampleRate = 48_000
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 48_000),
            isDSD: false,
            enableDoP: false
        )
        #expect(harness.session.calls.isEmpty)
    }

    @Test func decoderSessionConfiguresDoPExactly() throws {
        let harness = B5Harness()
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 192_000),
            isDSD: true,
            enableDoP: true
        )
        #expect(harness.session.calls.contains("setCategory"))
        #expect(harness.session.calls.contains("setPreferredSampleRate:192000.0"))
        #expect(harness.session.calls.contains("setPreferredIOBufferDuration:0.04"))
        #expect(harness.manager.lastConfiguredSampleRate == 192_000)
    }

    @Test func decoderSessionFallsBackThroughRates() throws {
        let harness = B5Harness()
        harness.session.failingCall = "setPreferredSampleRate:192"
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 192_000),
            isDSD: true,
            enableDoP: true
        )
        #expect(harness.session.calls.contains("setPreferredSampleRate:176400.0"))
        #expect(harness.manager.lastConfiguredSampleRate == 176_400)
    }

    @Test func decoderSessionFallsBackThroughBuffers() throws {
        let harness = B5Harness()
        harness.session.failingCall = "setPreferredIOBufferDuration:0.04"
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 192_000),
            isDSD: true,
            enableDoP: true
        )
        #expect(harness.session.calls.contains("setPreferredIOBufferDuration:0.03"))
    }

    @Test func decoderSessionRetriesActivationWithEmptyOptions() throws {
        let harness = B5Harness()
        harness.session.failFirstActivation = true
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 192_000),
            isDSD: true,
            enableDoP: true
        )
        #expect(harness.session.calls.contains("setActive:true"))
    }

    @Test func decoderSessionDSDPCMConfiguresRate() throws {
        let harness = B5Harness()
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 352_800),
            isDSD: true,
            enableDoP: false
        )
        #expect(harness.session.calls.contains("setPreferredSampleRate:352800.0"))
        #expect(harness.manager.lastConfiguredSampleRate == 352_800)
    }

    @Test func decoderSessionStandardPathConfiguresRate() throws {
        let harness = B5Harness()
        try harness.manager.configureAudioSessionForDecoder(
            harness.media(processingRate: 44_100),
            isDSD: false,
            enableDoP: false
        )
        #expect(harness.session.calls.first == "setCategory")
        #expect(harness.session.calls.contains("setPreferredSampleRate:44100.0"))
        #expect(harness.manager.lastConfiguredSampleRate == 44_100)
    }

    // MARK: 外置 DAC 判定

    @Test func dacDetectionRecognisesExternalDevices() async {
        let harness = B5Harness()

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "USB DAC", portType: .usbAudio)]
        #expect(await harness.manager.checkForExternalDAC())

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "FiiO K7", portType: .headphones)]
        #expect(await harness.manager.checkForExternalDAC())

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "LINE OUT", portType: .lineOut)]
        #expect(await harness.manager.checkForExternalDAC())

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "LDAC Headset", portType: .bluetoothA2DP)]
        #expect(await harness.manager.checkForExternalDAC())

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "External DAC", portType: .virtual)]
        #expect(await harness.manager.checkForExternalDAC())

        harness.session.routeOutputs = []
        harness.session.routeInputs = [SFBAudioRoutePort(portName: "USB Audio", portType: .usbAudio)]
        #expect(await harness.manager.checkForExternalDAC())
    }

    @Test func dacDetectionRejectsComputersAndBuiltInOutput() async {
        let harness = B5Harness()

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "MacBook Pro Speakers", portType: .headphones)]
        #expect(!(await harness.manager.checkForExternalDAC()))

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "AirPods Pro", portType: .headphones)]
        #expect(!(await harness.manager.checkForExternalDAC()))

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "iPhone Speaker", portType: .builtInSpeaker)]
        #expect(!(await harness.manager.checkForExternalDAC()))

        harness.session.routeOutputs = [SFBAudioRoutePort(portName: "Receiver", portType: .builtInReceiver)]
        #expect(!(await harness.manager.checkForExternalDAC()))
    }

    // MARK: 生产实现（只碰临时 fixture / 系统会话只读）

    @Test func systemProberReadsRealFixture() async throws {
        let url = try TestAudioFixtures.writeFixture(
            "b5-probe",
            base64: TestAudioFixtures.flacEmpty,
            ext: "flac"
        )
        let media = try await SystemSFBMediaProber().probe(url: url, enableDoP: false)
        let probed = try #require(media)
        #expect(probed.processingFormat.sampleRate > 0)
        #expect(probed.decoder != nil)
        #expect(probed.track != nil)
        #expect(probed.trackDuration > 0)
    }

    @Test func productionResolversFallBackToSystemImplementations() {
        let manager = SFBAudioEngineManager(dependencies: SFBEngineDependencies(makePlayer: { nil }))
        #expect(manager.playerServices == nil)
        _ = manager.mediaProber
        _ = manager.timerServices
        _ = manager.sessionServices
        _ = manager.workServices
    }

    @Test func systemSessionExposesCurrentRoute() {
        let session = SystemSFBDecoderAudioSession.shared
        _ = session.category
        _ = session.mode
        _ = session.isOtherAudioPlaying
        #expect(session.sampleRate >= 0)
        #expect(session.routeOutputs.count == session.routeOutputPortTypes.count)
        #expect(session.ioBufferDuration >= 0)
    }
}
