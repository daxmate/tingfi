//
//  PlaybackLoadTrackTests.swift
//  TingFiTests
//
//  S4：PlayerEngine.performLoadTrack（PC 载入链）三段出口的注入缝回归。
//
//  为什么需要：S1/S2/S3 把队列决策、队列编排、清理/直开/倍速都做成了可测，
//  但 PC 里最大的一块执行链（bookmark 解析 → 文件检查 → 路由三选一 → 会话/引擎装配
//  → Now Playing）仍然直连 LibraryIndexer / FileManager / SFBAudioEngineManager /
//  KaraokeController / PlayHistoryRecorder，单测跑不到（S3 合入后 diff 覆盖率缺口就死在这里）。
//
//  做法：三条 seam（loadSourceSeam / engineHandoffSeam / loadFinishingSeam）+ 复用既有
//  queueSeam / teardownSeam / telemetry / audioSession / audioGraph 注入，一个替身类记录
//  全部出口的**调用顺序**；生产路径 = seam 为 nil 时落回引擎自身（conformance 零胶水）。
//
//  两类用例：
//    1) 行为：native 成功 / 文件不存在 / DSD 走 SFB / SFB 失败 / 保位 / 预载命中 / 历史结算
//    2) 代次：在 7 个可达的 await 边界「模拟新载入开始」，断言旧载入在 guard 处退出、
//       绝不回写引擎状态（播 A 显示 B / 双声的防线）。
//       第 8 个 guard（prepareDecoded 之后）需要真解码器才能越过 prepareDecodedSource，
//       按任务包 §5「不要为覆盖率伪造」不做 —— 见报告里的 guard 清单。
//
//  为什么每个用例 new 一个 PlayerEngine：见 PlayerEngineQueueTests（seam 是实例状态，
//  共用 .shared 会泄漏到并行 suite）。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

/// 载入链替身总闸：来源 / 交接 / 收尾 / 队列 / 清理 / telemetry / 会话 / 图 / 路由 / 历史
/// 全落在一个对象上，calls 就是「载入链到底按什么顺序碰了谁」的唯一证据。
@MainActor
private final class LoadHarness: PlaybackTrackSourceServing,
    PlaybackEngineHandoffServing, PlaybackLoadFinishingServing, PlaybackQueueServing,
    PlaybackTeardownServing, PlaybackTelemetryPublishing, PlaybackPauseStopPublishing,
    PlaybackAudioSessionControlling, PlaybackAudioGraphControlling, PlaybackRoutingControlling {
    enum Call: Equatable {
        case karaokeReset
        case cancelCrossfade(Bool)
        case elapsed
        case historyEnded(String?)
        case cleanupCancelCompletions
        case cleanupClearDecoded
        case cleanupStopTimer
        case cleanupStopDecks
        case cleanupStopSFB
        case resolveBookmark(String)
        case startSecurityScope(String)
        case stopSecurityScope(String)
        case removeFileProtection(String)
        case fileExists(String)
        case openNative(String)
        case prepareDecoded(String)
        case sfbLoad(String)
        case sfbStop
        case sfbSeek(Double)
        case resetSessionForNative
        case resetEngineForNative
        case ensureSession
        case activateSession
        case configureSession(Double)
        case ensureEngine
        case remoteCommands
        case awaitArtwork
        case skipSilence(String)
        case nowPlaying
        case startTimer
        case widget
    }

    /// 「模拟新载入开始」可在哪些边界注入：同步出口 = 立即顶掉代次；async 出口 = 用 gate 挂起。
    enum Stage {
        case cleanupStopTimer, resolveBookmark, startSecurityScope, removeFileProtection,
             openNative, sfbLoad, sfbDuration, configureSession, awaitArtwork, skipSilence
    }

    private(set) var calls: [Call] = []

    var bookmarkURL: URL?
    var startScopeResult = true
    var fileExistsResult = true
    var sfbLoadError: (any Error)?
    var sfbDurationValue: TimeInterval = 0
    var sfbIsPlayingValue = false
    var elapsedValue: TimeInterval = 42
    var openNativeResult: AVAudioFile?

    /// 代次注入：某边界「新载入开始」。
    var bumpStages: Set<Stage> = []
    var onStageBump: (() -> Void)?

    /// async 边界挂起：等测试放行（放行前测试可先 bump）。
    var gate: Stage?
    private(set) var gateEntered = false
    private var gateContinuation: CheckedContinuation<Void, Never>?

    func enter(_ stage: Stage) {
        if bumpStages.contains(stage) { onStageBump?() }
    }

    func gateIfNeeded(_ stage: Stage) async {
        guard gate == stage else { return }
        gateEntered = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gateContinuation = continuation
        }
    }

    func releaseGate() {
        gateContinuation?.resume()
        gateContinuation = nil
    }

    // MARK: - PlaybackTrackSourceServing

    func resolveBookmarkForTrack(_ track: Track) async -> URL? {
        calls.append(.resolveBookmark(track.stableId))
        await gateIfNeeded(.resolveBookmark)
        return bookmarkURL
    }

    func startAccessingSecurityScopedResource(_ url: URL) -> Bool {
        calls.append(.startSecurityScope(url.path))
        enter(.startSecurityScope)
        return startScopeResult
    }

    func stopAccessingSecurityScopedResource(_ url: URL) {
        calls.append(.stopSecurityScope(url.path))
    }

    func fileExists(atPath path: String) -> Bool {
        calls.append(.fileExists(path))
        return fileExistsResult
    }

    func removeFileProtection(at url: URL) {
        calls.append(.removeFileProtection(url.path))
        enter(.removeFileProtection)
    }

    func openNativeAudioFile(at url: URL, qos _: DispatchQoS.QoSClass) async throws -> AVAudioFile {
        calls.append(.openNative(url.path))
        await gateIfNeeded(.openNative)
        enter(.openNative)
        guard let file = openNativeResult else { throw PlayerError.invalidAudioFile }
        return file
    }

    func prepareDecodedSource(
        at url: URL,
        track _: Track,
        wasUsingSFBEngine _: Bool
    ) async throws -> (source: DecodedTrackSource, format: AVAudioFormat, duration: TimeInterval) {
        calls.append(.prepareDecoded(url.path))
        throw PlayerError.invalidAudioFile
    }

    // MARK: - PlaybackEngineHandoffServing

    func sfbLoadAndPlay(url: URL) async throws {
        calls.append(.sfbLoad(url.path))
        await gateIfNeeded(.sfbLoad)
        if let error = sfbLoadError { throw error }
    }

    func sfbStop() { calls.append(.sfbStop) }

    func sfbSeek(to time: TimeInterval) throws {
        calls.append(.sfbSeek(time))
    }

    var sfbDuration: TimeInterval {
        enter(.sfbDuration)
        return sfbDurationValue
    }

    var sfbIsPlaying: Bool { sfbIsPlayingValue }

    func resetAudioSessionForNative() async { calls.append(.resetSessionForNative) }

    func resetAudioEngineForNative() { calls.append(.resetEngineForNative) }

    func configureAudioSession(for format: AVAudioFormat) async {
        calls.append(.configureSession(format.sampleRate))
        await gateIfNeeded(.configureSession)
        enter(.configureSession)
    }

    // MARK: - PlaybackLoadFinishingServing

    func karaokeResetForNewTrack() { calls.append(.karaokeReset) }

    func cancelCrossfade(restoreGain: Bool) { calls.append(.cancelCrossfade(restoreGain)) }

    func awaitFirstArtworkForCurrentTrack() async {
        calls.append(.awaitArtwork)
        await gateIfNeeded(.awaitArtwork)
    }

    func applySkipSilenceStartIfNeeded(track: Track, url _: URL) async {
        calls.append(.skipSilence(track.stableId))
        await gateIfNeeded(.skipSilence)
    }

    // MARK: - PlaybackQueueServing（载入链只用清理两项）

    func loadTrack(_ track: Track, preservePlaybackTime _: Bool) async -> Bool {
        calls.append(.openNative(track.stableId))
        return true
    }
    func play() {}
    func seek(to _: Double) async {}
    func attemptManualCrossfade(targetIndex _: Int) async -> Bool { false }
    func ensurePlayerStateRestored() async {}
    func cancelPendingCompletions() { calls.append(.cleanupCancelCompletions) }
    func stopAllCrossfadeDecks() { calls.append(.cleanupStopDecks) }
    func invalidatePreloadedNextAfterQueueChange() {}
    func tracksByStableIds(_: [String]) throws -> [Track] { [] }

    // MARK: - PlaybackTeardownServing

    func stopPlaybackTimer() {
        calls.append(.cleanupStopTimer)
        enter(.cleanupStopTimer)
    }
    func clearDecodedPlayback() { calls.append(.cleanupClearDecoded) }
    func stopSFBAudio() { calls.append(.cleanupStopSFB) }

    // MARK: - PlaybackTelemetryPublishing + PlaybackPauseStopPublishing

    func nowPlayingElapsedTime() -> TimeInterval {
        calls.append(.elapsed)
        return elapsedValue
    }
    func startPlaybackTimer() { calls.append(.startTimer) }
    func recordPlaybackBegan(track _: Track?, at _: TimeInterval) {}
    func recordPlaybackPaused(track _: Track?, at _: TimeInterval) {}
    func recordPlaybackEnded(track: Track?, at _: TimeInterval) {
        calls.append(.historyEnded(track?.stableId))
    }
    func savePlayerState() {}
    func updateNowPlayingInfoEnhanced() { calls.append(.nowPlaying) }
    func updateWidgetData() { calls.append(.widget) }
    func startBackgroundMonitoring() {}
    func endBackgroundMonitoring() {}
    func stopSilentPlaybackForPause() {}
    func preloadAndScheduleNextIfNeeded() {}
    func ensureAudioSessionNotificationsSetup() {}
    func ensureRemoteCommandsSetup() { calls.append(.remoteCommands) }

    // MARK: - PlaybackAudioSessionControlling

    func ensureAudioSessionSetup() { calls.append(.ensureSession) }
    func activateAudioSession() throws { calls.append(.activateSession) }

    // MARK: - PlaybackAudioGraphControlling

    func ensureAudioEngineSetup(with _: AVAudioFormat?) { calls.append(.ensureEngine) }
    var isAudioEngineRunning: Bool { false }
    func startAudioEngine() throws {}
    @discardableResult
    func scheduleSegment(
        from _: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool { false }
    func playActivePlayerNode() {}

    // MARK: - PlaybackRoutingControlling

    var isColdStartPlayPending = false
    func ensureColdStartPlayback(reason _: String) {}
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() {}
    func reloadCurrentTrackThenReplay() {}
}

@MainActor
private struct LoadFixture {
    let engine: PlayerEngine
    let harness: LoadHarness
    let dir: URL

    init() throws {
        harness = LoadHarness()
        engine = PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: harness,
            audioSession: harness,
            telemetry: harness,
            routing: harness
        ))
        engine.loadSourceSeam = harness
        engine.engineHandoffSeam = harness
        engine.loadFinishingSeam = harness
        engine.queueSeam = harness
        engine.teardownSeam = harness
        harness.onStageBump = { [weak engine] in engine?.loadGeneration.begin() }
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-s4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// 真 WAV：8000Hz 单声道 0.1s 静音。
    func makeWAV(named name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800))
        buffer.frameLength = 800
        try file.write(from: buffer)
        return url
    }

    func track(_ stableId: String, at url: URL) -> Track {
        Track(stableId: stableId, title: stableId, path: url.path)
    }

    /// 异步挂起分支：起一个载入任务，等它到达 gate，bump 代次后放行。
    func bumpWhileSuspended(
        _ stage: LoadHarness.Stage,
        _ start: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        harness.gate = stage
        let task = Task { await start() }
        for _ in 0 ..< 5000 where !harness.gateEntered {
            await Task.yield()
        }
        #expect(harness.gateEntered, "载入没有到达挂起点")
        harness.onStageBump?()
        harness.releaseGate()
        return await task.value
    }

    func contains(_ call: LoadHarness.Call) -> Bool { harness.calls.contains(call) }
    func count(_ call: LoadHarness.Call) -> Int { harness.calls.filter { $0 == call }.count }
}

@MainActor
@Suite("S4 载入链三段协议", .serialized)
struct PlaybackLoadTrackTests {
    // MARK: - 行为

    @Test("native 成功：整条载入链按既有顺序走完")
    func nativeSuccessWholeChain() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "native.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        let track = f.track("s4-native", at: url)

        let ok = await f.engine.loadTrack(track)

        #expect(ok)
        #expect(f.engine.currentTrack?.stableId == "s4-native")
        #expect(f.engine.playbackState == .stopped) // usingSFBEngine == false
        #expect(f.engine.audioFile != nil)
        #expect(f.engine.isLoadingTrack == false)
        #expect(f.engine.duration > 0)
        // 顺序即行为：换曲收尾 → 历史结算 → 清理 → 来源 → 路由 → 装配 → 发布
        #expect(f.harness.calls == [
            .karaokeReset, .cancelCrossfade(false), .elapsed, .historyEnded(nil),
            .cleanupCancelCompletions, .cleanupClearDecoded, .cleanupStopTimer, .cleanupStopDecks,
            .resolveBookmark("s4-native"), .removeFileProtection(url.path), .fileExists(url.path),
            .openNative(url.path),
            .ensureSession, .activateSession, .configureSession(8000), .ensureEngine,
            .remoteCommands, .awaitArtwork, .skipSilence("s4-native"), .nowPlaying,
        ])
    }

    @Test("文件不存在：抛 fileNotFound + 用户可见提示，不碰解码器")
    func missingFileSetsVisibleFailure() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "gone.wav")
        let track = f.track("s4-missing", at: url)
        try FileManager.default.removeItem(at: url)
        f.harness.fileExistsResult = false

        let ok = await f.engine.loadTrack(track)

        #expect(!ok)
        #expect(f.engine.playbackErrorMessage == PlaybackFailureMessage
            .messageKey(pathExtension: "wav").localized)
        #expect(f.engine.playbackState == .stopped)
        #expect(f.engine.isLoadingTrack == false)
        #expect(f.engine.audioFile == nil)
        #expect(!f.contains(.openNative(url.path)))
    }

    @Test("DSD 路由：走 SFB 替身，usingSFBEngine 真、时长/播放态取自引擎")
    func dsdRoutesToSFB() async throws {
        let f = try LoadFixture()
        let url = f.dir.appendingPathComponent("dsd.dsf")
        f.harness.fileExistsResult = true
        f.harness.sfbDurationValue = 123.5
        f.harness.sfbIsPlayingValue = true
        let track = f.track("s4-dsd", at: url)

        let ok = await f.engine.loadTrack(track)

        #expect(ok)
        #expect(f.engine.usingSFBEngine)
        #expect(f.engine.duration == 123.5)
        #expect(f.engine.playbackState == .playing)
        #expect(f.contains(.sfbLoad(url.path)))
        #expect(f.contains(.startTimer))
        #expect(f.contains(.widget))
        #expect(f.contains(.awaitArtwork)) // 封面门控对所有路由都跑（只在 SFB 内跳过跳静音）
        #expect(!f.contains(.skipSilence("s4-dsd")))
    }

    @Test("SFB 失败：错误向上抛、失败态可见，usingSFBEngine 不被置真")
    func sfbFailureRethrows() async throws {
        let f = try LoadFixture()
        let url = f.dir.appendingPathComponent("bad.dsf")
        f.harness.fileExistsResult = true
        f.harness.sfbLoadError = PlayerError.audioEngineError
        let track = f.track("s4-sfb-fail", at: url)

        let ok = await f.engine.loadTrack(track)

        #expect(!ok)
        #expect(!f.engine.usingSFBEngine)
        #expect(f.engine.playbackErrorMessage != nil)
        #expect(f.engine.playbackState == .stopped)
        #expect(!f.contains(.sfbStop)) // catch 只复位标记后 rethrow
    }

    @Test("preservePlaybackTime：true 保位、false 归零")
    func preservePlaybackTimeKeepsOffsets() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "keep.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.engine.seekTimeOffset = 12.5
        f.engine.playbackTime = 12.5

        let kept = await f.engine.loadTrack(f.track("s4-keep", at: url), preservePlaybackTime: true)
        #expect(kept)
        #expect(f.engine.seekTimeOffset == 12.5)
        #expect(f.engine.playbackTime == 12.5)

        let f2 = try LoadFixture()
        f2.harness.openNativeResult = try AVAudioFile(forReading: url)
        f2.engine.seekTimeOffset = 12.5
        f2.engine.playbackTime = 12.5
        let reset = await f2.engine.loadTrack(f2.track("s4-reset", at: url), preservePlaybackTime: false)
        #expect(reset)
        #expect(f2.engine.seekTimeOffset == 0)
        #expect(f2.engine.playbackTime == 0)
    }

    @Test("预载命中：复用已预载文件、不重开，预载状态清空")
    func preloadedFileIsReused() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "pre.wav")
        let preloaded = try AVAudioFile(forReading: url)
        let track = f.track("s4-pre", at: url)
        f.engine.nextTrack = track
        f.engine.nextAudioFile = preloaded

        let ok = await f.engine.loadTrack(track)

        #expect(ok)
        #expect(f.engine.audioFile === preloaded)
        #expect(!f.contains(.openNative(url.path)))
        #expect(f.engine.nextAudioFile == nil)
        #expect(f.engine.nextTrack == nil)
    }

    @Test("历史结算：cleanup 之前记 1 次，记的是上一首")
    func historySettlesBeforeCleanupExactlyOnce() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "hist.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.engine.currentTrack = Track(stableId: "s4-prev", title: "Prev", path: url.path)

        let ok = await f.engine.loadTrack(f.track("s4-hist", at: url))

        #expect(ok)
        #expect(f.count(.historyEnded("s4-prev")) == 1)
        #expect(f.count(.historyEnded("s4-hist")) == 0)
        let history = try #require(f.harness.calls.firstIndex(of: .historyEnded("s4-prev")))
        let cleanup = try #require(f.harness.calls.firstIndex(of: .cleanupCancelCompletions))
        #expect(history < cleanup)
    }

    @Test("上一首从 SFB 来：换 native 前复位会话与引擎，清理走 SFB 停播")
    func switchingFromSFBResetsSessionAndEngine() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "from-sfb.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.engine.usingSFBEngine = true

        let ok = await f.engine.loadTrack(f.track("s4-from-sfb", at: url))

        #expect(ok)
        #expect(!f.engine.usingSFBEngine)
        #expect(f.contains(.cleanupStopSFB))
        #expect(f.contains(.resetSessionForNative))
        #expect(f.contains(.resetEngineForNative))
        // DoP 配置不兼容：复位必须发生在按格式配置会话之前
        let reset = try #require(f.harness.calls.firstIndex(of: .resetSessionForNative))
        let configure = try #require(f.harness.calls.firstIndex(of: .configureSession(8000)))
        #expect(reset < configure)
    }

    @Test("解码路由准备失败：错误可见、不把解码源留在属性上")
    func decodedPreparationFailureIsVisible() async throws {
        let f = try LoadFixture()
        let url = f.dir.appendingPathComponent("decoded.ogg")
        f.harness.fileExistsResult = true
        let track = f.track("s4-decoded", at: url)

        let ok = await f.engine.loadTrack(track)

        #expect(!ok)
        #expect(f.contains(.prepareDecoded(url.path)))
        #expect(f.engine.playbackErrorMessage != nil)
        #expect(f.engine.decodedSource == nil)
        #expect(!f.engine.usingSFBEngine)
    }

    @Test("bookmark 文件无法开启安全作用域：按文件不可用处理")
    func bookmarkWithoutSecurityScopeFails() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "scope.wav")
        f.harness.bookmarkURL = url
        f.harness.startScopeResult = false
        let track = f.track("s4-scope", at: url)

        let ok = await f.engine.loadTrack(track)

        #expect(!ok)
        #expect(f.contains(.startSecurityScope(url.path)))
        #expect(!f.contains(.fileExists(url.path))) // 在存在性检查之前就失败
        #expect(f.engine.playbackErrorMessage != nil)
    }

    @Test("生产 witness：文件系统三出口直连原实现")
    func productionSourceWitnessForwardsToFileManager() throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "witness.wav")

        #expect(f.engine.fileExists(atPath: url.path))
        #expect(!f.engine.fileExists(atPath: url.path + ".missing"))
        // 其余两个出口在非 security-scoped 文件上返回值/效果依系统而定：这里只锁「能直连不崩」。
        _ = f.engine.startAccessingSecurityScopedResource(url)
        f.engine.stopAccessingSecurityScopedResource(url)
        f.engine.removeFileProtection(at: url)
    }

    // MARK: - 代次 guard（await 边界上新载入开始 → 旧载入必须原地退出）

    @Test("代次 guard 1/10（cleanup 之后）：旧载入不开始解析来源")
    func staleLoadStopsAfterCleanup() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g1.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.harness.bumpStages = [.cleanupStopTimer]

        let ok = await f.engine.loadTrack(f.track("s4-g1", at: url))

        #expect(!ok)
        #expect(f.engine.currentTrack == nil)
        #expect(f.engine.audioFile == nil)
        #expect(!f.contains(.resolveBookmark("s4-g1")))
    }

    @Test("代次 guard 2/10（bookmark 解析之后）：新代次取消在途载入，不往下走")
    func staleLoadStopsAfterBookmark() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g2.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        let track = f.track("s4-g2", at: url)

        let ok = await f.bumpWhileSuspended(.resolveBookmark) {
            await f.engine.loadTrack(track)
        }

        #expect(!ok)
        #expect(f.engine.audioFile == nil)
        #expect(!f.contains(.openNative(url.path)))
        #expect(!f.contains(.ensureSession))
    }

    @Test("代次 guard 3/10（bookmark 分支之后）：旧载入不碰文件存在性/路由")
    func staleLoadStopsAfterBookmarkBranch() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g3.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.harness.bookmarkURL = url
        f.harness.bumpStages = [.startSecurityScope]

        let ok = await f.engine.loadTrack(f.track("s4-g3", at: url))

        #expect(!ok)
        #expect(f.contains(.startSecurityScope(url.path)))
        #expect(!f.contains(.removeFileProtection(url.path)))
        #expect(!f.contains(.openNative(url.path)))
    }

    @Test("代次 guard 5/10（打开 native 文件之后）：旧文件不写回 audioFile")
    func staleLoadStopsAfterOpenNative() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g3.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.harness.bumpStages = [.openNative]

        let ok = await f.engine.loadTrack(f.track("s4-g3", at: url))

        #expect(!ok)
        #expect(f.engine.audioFile == nil)
        #expect(!f.contains(.ensureSession))
    }

    @Test("代次 guard 4/10（SFB 载入之后）：停掉 SFB 引擎后退出，不置 usingSFBEngine")
    func staleLoadStopsAfterSFBLoad() async throws {
        let f = try LoadFixture()
        let url = f.dir.appendingPathComponent("g4.dsf")
        f.harness.fileExistsResult = true
        let track = f.track("s4-g4", at: url)

        let ok = await f.bumpWhileSuspended(.sfbLoad) {
            await f.engine.loadTrack(track)
        }

        #expect(!ok)
        #expect(f.contains(.sfbStop))
        #expect(!f.engine.usingSFBEngine)
        #expect(!f.contains(.remoteCommands))
    }

    @Test("代次 guard 7/10（路由 switch 之后）：不发布新曲、不装远端命令")
    func staleLoadStopsBeforePublishing() async throws {
        let f = try LoadFixture()
        let url = f.dir.appendingPathComponent("g5.dsf")
        f.harness.fileExistsResult = true
        f.harness.sfbIsPlayingValue = true
        // 该 guard 之后没有任何 await，生产上只能由同步出口顶掉代次；这里用 sfbDuration 读口注入，
        // 证明它与前一个 guard 是两道独立校验（不是可合并的死代码）。
        f.harness.bumpStages = [.sfbDuration]

        let ok = await f.engine.loadTrack(f.track("s4-g5", at: url))

        #expect(!ok)
        #expect(!f.contains(.remoteCommands))
        #expect(!f.contains(.nowPlaying))
        #expect(!f.contains(.startTimer))
        #expect(f.engine.playbackState == .loading)
    }

    @Test("代次 guard 8/10（会话配置之后）：不发布 Now Playing")
    func staleLoadStopsAfterSessionSetup() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g6.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        f.harness.bumpStages = [.configureSession]

        let ok = await f.engine.loadTrack(f.track("s4-g6", at: url))

        #expect(!ok)
        #expect(!f.contains(.remoteCommands))
        #expect(!f.contains(.awaitArtwork))
        #expect(f.engine.audioFile != nil) // guard 之前已落地；之后一律不写
        #expect(f.engine.playbackState == .loading)
    }

    @Test("代次 guard 9/10（首图等待之后）：不做跳静音起播")
    func staleLoadStopsAfterArtwork() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g7.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        let track = f.track("s4-g7", at: url)

        let ok = await f.bumpWhileSuspended(.awaitArtwork) {
            await f.engine.loadTrack(track)
        }

        #expect(!ok)
        #expect(!f.contains(.skipSilence("s4-g7")))
        #expect(!f.contains(.nowPlaying))
    }

    @Test("代次 guard 10/10（跳静音之后）：不发布 Now Playing、不置播放态")
    func staleLoadStopsAfterSkipSilence() async throws {
        let f = try LoadFixture()
        let url = try f.makeWAV(named: "g8.wav")
        f.harness.openNativeResult = try AVAudioFile(forReading: url)
        let track = f.track("s4-g8", at: url)

        let ok = await f.bumpWhileSuspended(.skipSilence) {
            await f.engine.loadTrack(track)
        }

        #expect(!ok)
        #expect(!f.contains(.nowPlaying))
        #expect(!f.contains(.startTimer))
        #expect(f.engine.playbackState == .loading)
    }
}
