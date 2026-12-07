//
//  PlayerEngineDecodedPlaybackTests.swift
//  TingFiTests
//
//  Q7-2 B6a：解码播放路径（+DecodedPlayback / +DecodedScheduling / DecodedPlaybackPump）
//  注入化后的分支回归。
//
//  为什么需要：解码路由原先直接构造 SFBTrack / 解码器 / DecodedTrackSource，并把块排到
//  AVAudioPlayerNode —— 未挂载节点调 scheduleBuffer 会抛 ObjC 异常直接崩测试，所以载入、
//  起播、seek、曲终、排段回调一条都执行不到。B6a 把这两处收进 DecodedSourceProbing /
//  DecodedBufferSinking 后，本文件用替身真实执行每条分支。
//
//  覆盖面（用例名即分支）：
//    prepareDecodedSource：成功 / 无解码器 / 非法格式 / 时长兜底 / SFB 切回复位
//    startDecodedPlayback：正常 / 引擎未 running 需 start / 启动失败 / 代次被作废
//    seekDecoded：playing / paused / seek 失败
//    handleDecodedPlaybackCompletion：正常播完 / 重复回调 / 异常结束 / 未在播
//    currentTimeForCurrentNativeFile：decoded / native / fallback
//    pump：.dataPlayedBack 补排链 / 播完后不再触发 / abort 只回调一次 / 代次失效
//
//  行为等价性：生产 conformance 逐字转调原调用（DecodedBufferSinking 转 node.scheduleBuffer、
//  SystemDecodedSourceProber 转 SFBTrack + 解码器 + DecodedTrackSource）；本文件只锁
//  「分支走到哪个出口 + 引擎状态」。
//
// target: ios-only
//
import AVFoundation
import Foundation
import SFBAudioEngine
import Testing

@testable import TingFi

// MARK: - 测试替身

/// 依赖替身：音频图 / 会话 / 遥测 / deck 四个面，记录调用顺序并按需注入失败。
@MainActor
private final class RecordingDecodedDependencies: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackDeckControlling {
    private(set) var calls: [String] = []
    var isAudioEngineRunning = true
    var isActiveDeckPlaying = false
    var startEngineError: (any Error)?
    var sampleTime: AVAudioFramePosition?

    func count(_ name: String) -> Int { calls.filter { $0 == name }.count }

    func reset() {
        calls.removeAll()
        isAudioEngineRunning = true
        isActiveDeckPlaying = false
        startEngineError = nil
        sampleTime = nil
    }

    // MARK: PlaybackAudioGraphControlling

    func ensureAudioEngineSetup(with _: AVAudioFormat?) { calls.append("ensureEngine") }

    func startAudioEngine() throws {
        calls.append("startEngine")
        if let startEngineError { throw startEngineError }
        isAudioEngineRunning = true
    }

    func stopAllCrossfadeDecks() { calls.append("stopDecks") }

    func scheduleSegment(
        from _: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool {
        calls.append("scheduleSegment")
        return true
    }

    func playActivePlayerNode() { calls.append("playNode") }

    // MARK: PlaybackAudioSessionControlling

    func ensureAudioSessionSetup() { calls.append("ensureSession") }

    func activateAudioSession() throws { calls.append("activateSession") }

    // MARK: PlaybackTelemetryPublishing

    func nowPlayingElapsedTime() -> TimeInterval { 0 }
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

    // MARK: PlaybackDeckControlling

    func stopAndResetDeck(_ deck: CrossfadeDeck) { calls.append("resetDeck:\(deck)") }
    func playDeck(_ deck: CrossfadeDeck) { calls.append("playDeck:\(deck)") }

    func scheduleDeckSegment(
        _ deck: CrossfadeDeck,
        file _: AVAudioFile,
        startingFrame _: AVAudioFramePosition,
        frameCount _: AVAudioFrameCount,
        completion _: @escaping @Sendable () -> Void
    ) {
        calls.append("scheduleDeck:\(deck)")
    }

    func setDeckGain(_ deck: CrossfadeDeck, decibels _: Float) { calls.append("gain:\(deck)") }
    func deckElapsedSeconds(_ deck: CrossfadeDeck, sampleRate _: Double) -> Double {
        calls.append("elapsed:\(deck)")
        return 0
    }

    func activeDeckSampleTime() -> AVAudioFramePosition? { sampleTime }
}

/// 载入链「引擎交接」替身：只用于验证 SFB → 解码路由的会话 / 引擎复位顺序。
@MainActor
private final class RecordingHandoff: PlaybackEngineHandoffServing {
    private(set) var calls: [String] = []
    var duration: TimeInterval = 0
    var isPlaying = false

    func sfbLoadAndPlay(url _: URL) async throws { calls.append("sfbLoadAndPlay") }
    func sfbStop() { calls.append("sfbStop") }
    var sfbDuration: TimeInterval { duration }
    var sfbIsPlaying: Bool { isPlaying }
    func configureAudioSession(for _: AVAudioFormat) async { calls.append("configureSession") }
    func resetAudioSessionForNative() async { calls.append("resetSession") }
    func resetAudioEngineForNative() { calls.append("resetEngine") }
}

/// 传输动作替身（本文件不驱动 play() 的路由分支，只满足依赖集合）。
@MainActor
private final class StubRouting: PlaybackRoutingControlling {
    var isColdStartPlayPending = false
    func ensureColdStartPlayback(reason _: String) {}
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() {}
    func reloadCurrentTrackThenReplay() {}
}

/// 解码源探测替身：probe 结果 / 时长 / 装配失败均可配置。
@MainActor
private final class FakeDecodedProber: DecodedSourceProbing {
    var probeResult: Result<DecodedSourceProbe, DecodedSourceProbeError> = .failure(.noAvailableDecoder)
    var duration: TimeInterval = 0
    private(set) var calls: [String] = []
    private(set) var probedURLs: [URL] = []
    private(set) var probedDoP: [Bool] = []

    func probe(url: URL, enableDoP: Bool) async throws -> DecodedSourceProbe {
        calls.append("probe")
        probedURLs.append(url)
        probedDoP.append(enableDoP)
        return try probeResult.get()
    }

    func durationSeconds(of _: DecodedTrackSource) async -> TimeInterval {
        calls.append("duration")
        return duration
    }
}

/// 排段 sink 替身：记录每次 scheduleBuffer 与回调；可自动回放或由测试手动触发。
@MainActor
private final class RecordingBufferSink: DecodedBufferSinking {
    private(set) var buffers: [AVAudioPCMBuffer] = []
    private(set) var handlers: [@Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void] = []
    /// true = 排入即视为「播完」（等价于队列立刻消费），false = 由测试手动驱动。
    var autoComplete = true

    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completionCallbackType: AVAudioPlayerNodeCompletionCallbackType,
        completionHandler: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void
    ) {
        buffers.append(buffer)
        handlers.append(completionHandler)
        if autoComplete { completionHandler(completionCallbackType) }
    }

    func fireAll() {
        for handler in handlers {
            handler(.dataPlayedBack)
        }
    }
}

private struct DecodedTestError: Error {}

/// 假 `PCMDecoding`：按请求帧数产出静音 PCM，可配置总长与 seek 失败。
private final class StubPCMDecoder: PCMDecoding {
    private let format: AVAudioFormat
    private let totalFrames: AVAudioFramePosition
    private var currentFrame: AVAudioFramePosition = 0
    private let seekError: (any Error)?

    init(
        sampleRate: Double = 44_100,
        channels: AVAudioChannelCount = 1,
        totalFrames: AVAudioFramePosition,
        seekError: (any Error)? = nil
    ) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
        self.totalFrames = totalFrames
        self.seekError = seekError
    }

    var inputSource: InputSource { fatalError("测试不使用 inputSource") }
    var sourceFormat: AVAudioFormat { format }
    var processingFormat: AVAudioFormat { format }
    var decodingIsLossless: Bool { false }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var isOpen: Bool { true }
    var supportsSeeking: Bool { true }
    var position: AVAudioFramePosition { currentFrame }
    var length: AVAudioFramePosition { totalFrames }

    func open() throws {}
    func close() throws {}

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DecodedTestError() }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length frameLength: AVAudioFrameCount) throws {
        let remaining = totalFrames - currentFrame
        guard remaining > 0 else {
            buffer.frameLength = 0
            return
        }
        let frames = min(AVAudioFrameCount(remaining), min(frameLength, buffer.frameCapacity))
        guard frames > 0 else {
            buffer.frameLength = 0
            return
        }
        if let data = buffer.floatChannelData {
            for channel in 0 ..< Int(buffer.format.channelCount) {
                for index in 0 ..< Int(frames) {
                    data[channel][index] = 0
                }
            }
        }
        buffer.frameLength = frames
        currentFrame += AVAudioFramePosition(frames)
    }

    func seek(to frame: AVAudioFramePosition) throws {
        if let seekError { throw seekError }
        currentFrame = max(0, min(frame, totalFrames))
    }
}

// MARK: - 用例

@MainActor
@Suite(.serialized)
struct PlayerEngineDecodedPlaybackTests {
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    // MARK: 辅助

    private func makeEngine(_ deps: RecordingDecodedDependencies) -> PlayerEngine {
        PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: deps,
            audioSession: deps,
            telemetry: deps,
            routing: StubRouting(),
            decks: deps
        ))
    }

    private func makeTrack(durationMs: Int? = 9_000) -> Track {
        Track(stableId: "decoded-test", title: "decoded-test", durationMs: durationMs, path: "/tmp/decoded-test.ogg")
    }

    /// 把引擎接到「已载入解码源」状态：真实 DecodedTrackSource + 假解码器（不碰音频硬件）。
    private func attachDecodedSource(
        to engine: PlayerEngine,
        frameCount: AVAudioFramePosition = 44_100,
        seekError: (any Error)? = nil
    ) throws {
        let decoder = StubPCMDecoder(totalFrames: frameCount, seekError: seekError)
        engine.decodedSource = try DecodedTrackSource(decoder: decoder, targetFormat: format)
        engine.decodedTargetFormat = format
        engine.duration = Double(frameCount) / format.sampleRate
        engine.currentTrack = makeTrack()
    }

    /// 构造一次成功的探测结果（源用假解码器装配，不碰音频硬件）。
    private func makeProbe(
        frameCount: AVAudioFramePosition = 44_100,
        openError: (any Error)? = nil
    ) throws -> DecodedSourceProbe {
        let decoder = StubPCMDecoder(totalFrames: frameCount)
        let source = try DecodedTrackSource(decoder: decoder, targetFormat: format)
        return DecodedSourceProbe(source: source, format: format, openError: openError)
    }

    /// 让步直到 sink 排入的块数稳定（pump 的取块 / 补排都在 MainActor 上以 Task 推进）。
    private func settle(_ sink: RecordingBufferSink, expected: Int? = nil) async {
        var stableRounds = 0
        for _ in 0 ..< 800 {
            await Task.yield()
            let count = sink.buffers.count
            if let expected, count < expected {
                stableRounds = 0
                continue
            }
            stableRounds += 1
            if stableRounds >= 24 { return }
        }
    }

    private func makeAudioFile(frames: AVAudioFrameCount) throws -> AVAudioFile {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-decoded-\(UUID().uuidString).wav")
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

    // MARK: - 1. prepareDecodedSource

    @Test("探测成功：装配解码源、走会话 / 引擎出口、采用解码时长")
    func prepareSuccessUsesProberAndDecodedDuration() async throws {
        let deps = RecordingDecodedDependencies()
        let prober = FakeDecodedProber()
        prober.probeResult = .success(try makeProbe())
        prober.duration = 12.5
        let engine = makeEngine(deps)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(prober: prober)

        let url = URL(fileURLWithPath: "/tmp/decoded-success.ogg")
        let result = try await engine.prepareDecodedSource(
            at: url,
            track: makeTrack(),
            wasUsingSFBEngine: false
        )

        #expect(result.duration == 12.5)
        #expect(result.format == format)
        #expect(prober.calls == ["probe", "duration"])
        #expect(prober.probedURLs == [url])
        #expect(prober.probedDoP == [false])
        #expect(deps.count("ensureSession") == 1)
        #expect(deps.count("activateSession") == 1)
        #expect(deps.count("ensureEngine") == 1)
    }

    @Test("从 SFB 切回：先复位会话 / 引擎，再按目标格式配置")
    func prepareFromSFBResetsBeforeConfiguring() async throws {
        let deps = RecordingDecodedDependencies()
        let prober = FakeDecodedProber()
        prober.probeResult = .success(try makeProbe(openError: DecodedTestError()))
        prober.duration = 1
        let handoff = RecordingHandoff()
        let engine = makeEngine(deps)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(prober: prober)
        engine.engineHandoffSeam = handoff

        _ = try await engine.prepareDecodedSource(
            at: URL(fileURLWithPath: "/tmp/decoded-sfb.ogg"),
            track: makeTrack(),
            wasUsingSFBEngine: true
        )

        #expect(handoff.calls == ["resetSession", "resetEngine", "configureSession"])
        #expect(deps.calls == ["ensureSession", "activateSession", "ensureEngine"])
    }

    @Test("没有可用解码器：抛 invalidAudioFile，不碰会话 / 引擎")
    func prepareWithoutDecoderThrows() async throws {
        let deps = RecordingDecodedDependencies()
        let prober = FakeDecodedProber()
        prober.probeResult = .failure(.noAvailableDecoder)
        let engine = makeEngine(deps)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(prober: prober)

        await #expect(throws: PlayerError.self) {
            try await engine.prepareDecodedSource(
                at: URL(fileURLWithPath: "/tmp/decoded-none.ogg"),
                track: makeTrack(),
                wasUsingSFBEngine: false
            )
        }
        #expect(prober.calls == ["probe"])
        #expect(deps.calls.isEmpty)
    }

    @Test("解码器输出格式非法：抛 invalidAudioFile，不装配源")
    func prepareWithInvalidFormatThrows() async throws {
        let deps = RecordingDecodedDependencies()
        let prober = FakeDecodedProber()
        prober.probeResult = .failure(.invalidProcessingFormat("0Hz/0ch"))
        let engine = makeEngine(deps)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(prober: prober)

        await #expect(throws: PlayerError.self) {
            try await engine.prepareDecodedSource(
                at: URL(fileURLWithPath: "/tmp/decoded-bad.ogg"),
                track: makeTrack(),
                wasUsingSFBEngine: false
            )
        }
        #expect(prober.calls == ["probe"])
        #expect(deps.calls.isEmpty)
    }

    @Test("解码时长为 0：落回曲目元数据时长")
    func prepareFallsBackToTrackDuration() async throws {
        let deps = RecordingDecodedDependencies()
        let prober = FakeDecodedProber()
        prober.probeResult = .success(try makeProbe())
        prober.duration = 0
        let engine = makeEngine(deps)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(prober: prober)

        let result = try await engine.prepareDecodedSource(
            at: URL(fileURLWithPath: "/tmp/decoded-fallback.ogg"),
            track: makeTrack(durationMs: 9_000),
            wasUsingSFBEngine: false
        )
        #expect(result.duration == 9)
    }

    // MARK: - 2. startDecodedPlayback

    @Test("正常起播：装配 / 停 deck / 排段 / 播节点，位置写入 seekTimeOffset")
    func startDecodedPlaybackSchedulesFromPosition() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        let engine = makeEngine(deps)
        // 起播点在 3s，源必须长于 3s（10 秒 = 441_000 帧），否则解码器立刻到末尾，
        // targetDepth = 2 的预灌不可能满足（原用例用默认 1 秒源，断言与数据不自洽）。
        try attachDecodedSource(to: engine, frameCount: 441_000)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })

        #expect(engine.startDecodedPlayback(from: 3))

        #expect(deps.calls == ["ensureEngine", "stopDecks", "startBackground", "playNode"])
        #expect(engine.seekTimeOffset == 3)
        #expect(engine.nodeTimelineStartSampleTime == 0)
        await settleStable(sink)
        // 3s 起播（132_300 帧）→ 剩 308_700 帧：75 块 4096 + 尾块 1500 = 76 块。
        let scheduledFrames = sink.buffers.reduce(AVAudioFramePosition(0)) {
            $0 + AVAudioFramePosition($1.frameLength)
        }
        #expect(scheduledFrames == 308_700)
        #expect(sink.buffers.count == 76)
        #expect(sink.handlers.count == sink.buffers.count)
        #expect(sink.buffers.allSatisfy { $0.format == format })
    }

    @Test("引擎未运行：先 startAudioEngine 再排段")
    func startDecodedPlaybackStartsEngineWhenStopped() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        deps.isAudioEngineRunning = false
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })

        #expect(engine.startDecodedPlayback(from: 0))

        #expect(deps.calls == ["ensureEngine", "stopDecks", "startEngine", "startBackground", "playNode"])
        await settle(sink, expected: 2)
    }

    @Test("引擎启动失败：返回 false，不排段、不播节点")
    func startDecodedPlaybackFailsWhenEngineStartThrows() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        deps.isAudioEngineRunning = false
        deps.startEngineError = DecodedTestError()
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })

        #expect(engine.startDecodedPlayback(from: 0) == false)

        #expect(deps.calls == ["ensureEngine", "stopDecks", "startEngine"])
        #expect(sink.buffers.isEmpty)
    }

    @Test("没有解码源：直接返回 false（不碰出口）")
    func startDecodedPlaybackWithoutSourceReturnsFalse() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)

        #expect(engine.startDecodedPlayback(from: 0) == false)
        #expect(deps.calls.isEmpty)
    }

    @Test("代次被作废：旧代次的完成回调不推进引擎状态")
    func startDecodedPlaybackDropsStaleGenerationCompletion() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine, frameCount: 8_192)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })
        engine.isPlaying = true
        engine.playbackState = .playing

        #expect(engine.startDecodedPlayback(from: 0))
        engine.cancelPendingCompletions() // 暂停 / seek / 换曲的同一入口：作废旧代次
        deps.reset()

        await settle(sink)
        #expect(sink.buffers.count <= 2)
        #expect(deps.calls.isEmpty, "旧代次回调必须被丢弃")
        #expect(engine.playbackState == .playing)
        #expect(engine.isPlaying)
    }

    // MARK: - 2b. playDecoded（起播 / 恢复入口）

    @Test("playDecoded：会话装配 → 按 playbackTime 起播 → 遥测出口全走注入面")
    func playDecodedStartsFromStoredPosition() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        let engine = makeEngine(deps)
        // playbackTime = 5s，默认 1 秒源会被 seek 收敛到末尾 → 只排出 1 块（settle 超时假过）。
        try attachDecodedSource(to: engine, frameCount: 441_000)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })
        engine.playbackState = .paused
        engine.playbackTime = 5

        engine.playDecoded()

        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
        #expect(engine.seekTimeOffset == 5)
        #expect(deps.count("ensureSession") == 1)
        #expect(deps.count("activateSession") == 1)
        #expect(deps.count("playNode") == 1)
        #expect(deps.count("startTimer") == 1)
        #expect(deps.count("historyBegan") == 1)
        #expect(deps.count("stopSilent") == 1)
        #expect(deps.count("endBackground") == 1)
        #expect(deps.count("startBackground") >= 1)
        #expect(deps.count("nowPlaying") == 1)
        #expect(deps.count("widget") == 1)
        await settleStable(sink)
        // 5s 起播（220_500 帧）→ 剩 220_500 帧：53 块 4096 + 尾块 3412 = 54 块。
        let scheduledFrames = sink.buffers.reduce(AVAudioFramePosition(0)) {
            $0 + AVAudioFramePosition($1.frameLength)
        }
        #expect(scheduledFrames == 220_500)
        #expect(sink.buffers.count == 54)
        #expect(sink.handlers.count == sink.buffers.count)
    }

    @Test("playDecoded：载入中直接忽略（不碰会话 / 不改播放态）")
    func playDecodedIgnoredWhileLoading() throws {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine)
        engine.isLoadingTrack = true

        engine.playDecoded()

        #expect(deps.calls.isEmpty)
        #expect(!engine.isPlaying)
    }

    // MARK: - 3. seekDecoded

    @Test("playing 时 seek：停 deck → 源内 seek → 按新位置重排并继续播")
    func seekWhilePlayingReschedules() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine, frameCount: 441_000) // 10 秒
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })
        engine.isPlaying = true
        engine.playbackState = .playing

        await engine.seekDecoded(to: 4)

        #expect(engine.playbackTime == 4)
        #expect(engine.seekTimeOffset == 4)
        #expect(engine.nodeTimelineStartSampleTime == 0)
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
        #expect(deps.count("stopDecks") == 2, "seek 前停一次 + 重排前再停一次")
        #expect(deps.count("ensureEngine") == 2)
        #expect(deps.count("playNode") == 1)
        #expect(deps.count("startTimer") == 1)
        #expect(deps.count("nowPlaying") == 1)
    }

    @Test("paused 时 seek：只挪源与位置，不碰 deck / 不重排")
    func seekWhilePausedOnlyMovesSource() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine, frameCount: 441_000)
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })
        engine.isPlaying = false
        engine.playbackState = .paused

        await engine.seekDecoded(to: 6)

        #expect(engine.playbackTime == 6)
        #expect(engine.seekTimeOffset == 6)
        #expect(!engine.isPlaying)
        #expect(deps.count("stopDecks") == 0)
        #expect(deps.count("playNode") == 0)
        #expect(deps.count("startTimer") == 0)
        #expect(deps.calls == ["nowPlaying"])
        #expect(sink.buffers.isEmpty)
    }

    @Test("seek 失败（playing）：停播、上报可见错误、不重排")
    func seekFailureWhilePlayingStopsPlayback() async throws {
        let deps = RecordingDecodedDependencies()
        let sink = RecordingBufferSink()
        let engine = makeEngine(deps)
        try attachDecodedSource(to: engine, frameCount: 441_000, seekError: DecodedTestError())
        engine.decodedPlaybackSeams = DecodedPlaybackSeams(bufferSink: { sink })
        engine.isPlaying = true
        engine.playbackState = .playing

        await engine.seekDecoded(to: 4)

        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.playbackErrorMessage != nil)
        #expect(deps.count("stopTimer") == 1)
        #expect(deps.count("endBackground") == 1)
        #expect(deps.count("stopDecks") == 2)
        #expect(deps.count("nowPlaying") == 1)
        #expect(deps.count("playNode") == 0)
        #expect(sink.buffers.isEmpty)
    }

    // MARK: - 4. handleDecodedPlaybackCompletion

    @Test("正常播完：交给 handleTrackEnd 推进队列")
    func completionSuccessHandsOffToTrackEnd() async {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        try? attachDecodedSource(to: engine)
        engine.isPlaying = true
        let reached = CallCounter()
        engine.sleepTimerTrackEndInterceptor = {
            reached.bump()
            return true
        }

        engine.handleDecodedPlaybackCompletion(success: true)

        #expect(!engine.isPlaying)
        await settle(reached, expected: 1)
        #expect(reached.value == 1)
    }

    @Test("finished 后重复 success 回调：不再推进队列")
    func completionSuccessIsIdempotent() async {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        try? attachDecodedSource(to: engine)
        engine.isPlaying = true
        let reached = CallCounter()
        engine.sleepTimerTrackEndInterceptor = {
            reached.bump()
            return true
        }

        engine.handleDecodedPlaybackCompletion(success: true)
        engine.handleDecodedPlaybackCompletion(success: true)

        await settle(reached, expected: 1)
        #expect(reached.value == 1, "第二次回调因 isPlaying == false 被丢弃")
    }

    @Test("异常结束：停播、停 deck、上报可见错误")
    func completionFailureStopsAndReports() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        try? attachDecodedSource(to: engine)
        engine.isPlaying = true
        engine.playbackState = .playing

        engine.handleDecodedPlaybackCompletion(success: false)

        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.playbackErrorMessage != nil)
        #expect(deps.calls == ["stopTimer", "stopDecks", "endBackground", "nowPlaying"])
    }

    @Test("未在播时的异常回调：忽略（不重复上报）")
    func completionFailureWhenNotPlayingIsIgnored() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        try? attachDecodedSource(to: engine)
        engine.isPlaying = false

        engine.handleDecodedPlaybackCompletion(success: false)

        #expect(deps.calls.isEmpty)
        #expect(engine.playbackErrorMessage == nil)
    }

    @Test("没有解码源：完成回调直接忽略")
    func completionWithoutDecodedSourceIsIgnored() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        engine.currentTrack = makeTrack()
        engine.isPlaying = true

        engine.handleDecodedPlaybackCompletion(success: true)

        #expect(engine.isPlaying, "解码源为空时不得改播放态")
        #expect(deps.calls.isEmpty)
    }

    // MARK: - 5. currentTimeForCurrentNativeFile

    @Test("decoded 路由：用解码目标格式采样率作分母")
    func currentTimeUsesDecodedFormatDenominator() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        engine.decodedTargetFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)
        engine.duration = 10
        engine.seekTimeOffset = 0
        deps.sampleTime = 96_000 // 2 秒 @48k

        #expect(abs(engine.currentTimeForCurrentNativeFile() - 2) < 0.000_1)
    }

    @Test("native 路由：用音频文件处理格式采样率作分母")
    func currentTimeUsesAudioFileFormatDenominator() throws {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        engine.audioFile = try makeAudioFile(frames: 441_000)
        engine.duration = 10
        deps.sampleTime = 132_300 // 3 秒 @44.1k

        #expect(abs(engine.currentTimeForCurrentNativeFile() - 3) < 0.000_1)
    }

    @Test("无实时采样时间：退回冻结的 playbackTime（不污染实时位置缓存）")
    func currentTimeFallsBackToPlaybackTime() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)
        engine.decodedTargetFormat = format
        engine.playbackTime = 7.5
        deps.sampleTime = nil

        #expect(engine.currentTimeForCurrentNativeFile() == 7.5)
        #expect(engine.lastKnownPlaybackPosition == 0)
    }

    // MARK: - 6. pump（.dataPlayedBack 回调链）

    @Test("pump：每块播完立刻补排，源播完后正常收尾一次")
    func pumpRefillsOnEveryPlayedBackAndFinishesOnce() async throws {
        let sink = RecordingBufferSink()
        let source = try DecodedTrackSource(
            decoder: StubPCMDecoder(totalFrames: 20_000),
            targetFormat: format
        )
        let totalChunks = 5 // 4096 * 4 + 3616

        await confirmation("pump 正常播完") { confirm in
            let pump = DecodedPlaybackPump(
                sink: sink,
                source: source,
                isPipelineValid: { true }
            ) { success in
                #expect(success)
                confirm()
            }
            await pump.run()
        }

        #expect(sink.buffers.count == totalChunks)
        #expect(sink.buffers.allSatisfy { $0.format == format })
        #expect(sink.handlers.count == totalChunks)

        // finished 之后再来一次 .dataPlayedBack：不得再补排（回调链已断开）。
        sink.fireAll()
        await Task.yield()
        #expect(sink.buffers.count == totalChunks)
    }

    @Test("pump：代次失效时立即收尾 false，不排任何块")
    func pumpStopsWhenPipelineInvalid() async throws {
        let sink = RecordingBufferSink()
        let source = try DecodedTrackSource(
            decoder: StubPCMDecoder(totalFrames: 20_000),
            targetFormat: format
        )

        await confirmation("pump 以失败收尾") { confirm in
            let pump = DecodedPlaybackPump(
                sink: sink,
                source: source,
                isPipelineValid: { false }
            ) { success in
                #expect(!success)
                confirm()
            }
            await pump.run()
        }

        #expect(sink.buffers.isEmpty)
    }

    @Test("pump：abort 只回调一次")
    func pumpAbortFiresCompletionOnce() async throws {
        let sink = RecordingBufferSink()
        let source = try DecodedTrackSource(
            decoder: StubPCMDecoder(totalFrames: 20_000),
            targetFormat: format
        )

        await confirmation("abort 回调") { confirm in
            let pump = DecodedPlaybackPump(
                sink: sink,
                source: source,
                isPipelineValid: { true }
            ) { success in
                #expect(!success)
                confirm()
            }
            pump.abort()
            pump.abort()
            await Task.yield()
        }
        #expect(sink.buffers.isEmpty)
    }

    // MARK: - 7. 生产 conformance

    @Test("生产探测：真实 fixture 上取出解码器 / 格式 / 时长")
    func systemProberReadsRealFixture() async throws {
        let url = try TestAudioFixtures.writeFixture(
            "b6a-probe",
            base64: TestAudioFixtures.flacEmpty,
            ext: "flac"
        )
        let prober = SystemDecodedSourceProber()

        let probe = try await prober.probe(url: url, enableDoP: false)
        #expect(probe.format.sampleRate > 0)
        #expect(probe.format.channelCount > 0)

        let duration = await prober.durationSeconds(of: probe.source)
        #expect(duration > 0)
    }

    @Test("seam 为 nil：探测落回生产实现、sink 落回引擎当前 deck 节点")
    func seamsFallBackToProduction() {
        let deps = RecordingDecodedDependencies()
        let engine = makeEngine(deps)

        #expect(engine.decodedSourceProber is SystemDecodedSourceProber)
        #expect(engine.decodedBufferSink === engine.crossfadeActivePlayerNode)
    }
}

// MARK: - 计数盒

/// 跨闭包 / 跨隔离域的同步计数（NSLock，无 sleep、无轮询等待）。
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func bump() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}

// MARK: - 让步辅助（计数盒版）

@MainActor
private extension PlayerEngineDecodedPlaybackTests {
    func settle(_ counter: CallCounter, expected: Int) async {
        for _ in 0 ..< 800 {
            await Task.yield()
            if counter.value >= expected { return }
        }
    }

    /// 等到 sink 不再新增排段（连续 50 次让步无变化）——用于需要断言「最终总块数」的用例。
    func settleStable(_ sink: RecordingBufferSink, maxYields: Int = 6000) async {
        var lastCount = -1
        var stableRounds = 0
        for _ in 0 ..< maxYields {
            await Task.yield()
            let count = sink.buffers.count
            if count == lastCount {
                stableRounds += 1
                if stableRounds >= 50 { return }
            } else {
                stableRounds = 0
                lastCount = count
            }
        }
    }
}
