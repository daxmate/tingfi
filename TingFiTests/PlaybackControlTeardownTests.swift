//
//  PlaybackControlTeardownTests.swift
//  TingFiTests
//
//  S3：PlayerEngine+PlaybackControl 的三个可测点。
//
//    · openNativeAudioFile —— 临时 WAV / .dsf/.dff 拒绝（3001）/ 缺文件
//    · setPlaybackRate      —— timePitch bypass 与 1.0 往返（2026-08-31 失真回归锁）
//    · cleanupCurrentPlayback —— teardown seam 出口 / 顺序 / resetTime / security scope，
//                                以及「cleanup 不得 deactivate 音频会话」的文本守卫
//
//  所有用例都用 init(dependencies:) 造独立实例（理由同 PlayerEngineQueueTests：
//  .shared 会被并行 suite 读写，注入缝是实例状态）。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

/// cleanup 会经过的出口，按发生顺序记录（queueSeam 与 teardownSeam 共用一份日志）。
private enum TeardownCall: Equatable {
    case cancelCompletions
    case clearDecoded
    case stopTimer
    case stopSFB
    case stopDecks
}

/// 同时实现两个 seam：S3 只关心 cleanup 路径，队列其余出口一律空实现。
@MainActor
private final class RecordingPlaybackSeams: PlaybackQueueServing, PlaybackTeardownServing {
    private(set) var calls: [TeardownCall] = []

    // MARK: - PlaybackTeardownServing

    func stopPlaybackTimer() { calls.append(.stopTimer) }
    func clearDecodedPlayback() { calls.append(.clearDecoded) }
    func stopSFBAudio() { calls.append(.stopSFB) }

    // MARK: - PlaybackQueueServing（只记录 cleanup 用到的两个）

    func cancelPendingCompletions() { calls.append(.cancelCompletions) }
    func stopAllCrossfadeDecks() { calls.append(.stopDecks) }

    func loadTrack(_: Track, preservePlaybackTime _: Bool) async -> Bool { true }
    func play() {}
    func seek(to _: Double) async {}
    func attemptManualCrossfade(targetIndex _: Int) async -> Bool { false }
    func ensurePlayerStateRestored() async {}
    func invalidatePreloadedNextAfterQueueChange() {}
    func savePlayerState() {}
    func tracksByStableIds(_: [String]) throws -> [Track] { [] }
}

/// 只用于构造实例；cleanup 的出口全部被 seam 拦下，这些实现不会执行。
@MainActor
private final class TeardownTestDependencies: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackRoutingControlling {
    var isAudioEngineRunning = false
    var isColdStartPlayPending = false

    func ensureAudioEngineSetup(with _: AVAudioFormat?) {}
    func startAudioEngine() throws {}
    func stopAllCrossfadeDecks() {}
    func scheduleSegment(
        from _: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool { true }
    func playActivePlayerNode() {}

    func ensureAudioSessionSetup() {}
    func activateAudioSession() throws {}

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

    func ensureColdStartPlayback(reason _: String) {}
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() {}
    func reloadCurrentTrackThenReplay() {}
}

@MainActor
@Suite(.serialized)
struct PlaybackControlTeardownTests {
    private func makeEngine() -> PlayerEngine {
        let deps = TeardownTestDependencies()
        return PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: deps,
            audioSession: deps,
            telemetry: deps,
            routing: deps
        ))
    }

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tingfi-pc-s3-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. openNativeAudioFile

    @Test("openNativeAudioFile：合法 WAV → 返回可读 AVAudioFile")
    func openNativeAudioFileReadsWAV() async throws {
        let dir = try makeTempDir("wav")
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("tone.wav")
        // 写入器必须在读取前离开作用域：AVAudioFile 在 deinit 时才收尾 WAV 头，
        // 提前读会拿到 0 帧（首个版本就是这样红的）。
        do {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
            let writer = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 4410))
            buffer.frameLength = 4410
            try writer.write(from: buffer)
        }

        let engine = makeEngine()
        let audioFile = try await engine.openNativeAudioFile(at: url, qos: .utility)

        #expect(audioFile.length == 4410)
        #expect(audioFile.processingFormat.sampleRate == 44100)
    }

    @Test("openNativeAudioFile：.dsf / .dff 无条件拒绝（PlayerEngine 3001）")
    func openNativeAudioFileRejectsDSD() async throws {
        let dir = try makeTempDir("dsd")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = makeEngine()

        for ext in ["dsf", "dff"] {
            // 不需要真实文件：扩展名检查在存在性检查之前。
            let url = dir.appendingPathComponent("track.\(ext)")
            do {
                _ = try await engine.openNativeAudioFile(at: url, qos: .utility)
                Issue.record("\(ext) 应被拒绝，却返回了 AVAudioFile")
            } catch let error as NSError {
                #expect(error.domain == "PlayerEngine")
                #expect(error.code == 3001)
            }
        }
    }

    @Test("openNativeAudioFile：文件不存在 → PlayerError.fileNotFound")
    func openNativeAudioFileRejectsMissingFile() async throws {
        let dir = try makeTempDir("missing")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = makeEngine()

        do {
            _ = try await engine.openNativeAudioFile(
                at: dir.appendingPathComponent("ghost.flac"), qos: .utility
            )
            Issue.record("缺文件应抛错，却返回了 AVAudioFile")
        } catch let error as PlayerError {
            guard case .fileNotFound = error else {
                Issue.record("期望 fileNotFound，实际 \(error)")
                return
            }
        }
    }

    // MARK: - 2. setPlaybackRate

    @Test("倍速 1.0：bypass timePitch，rate == 1.0")
    func playbackRateAtOneBypassesTimePitch() {
        let engine = makeEngine()

        engine.setPlaybackRate(1.0)

        #expect(engine.timePitchNode.auAudioUnit.shouldBypassEffect)
        #expect(engine.timePitchNode.rate == 1.0)
        #expect(engine.currentPlaybackRate == 1.0)
    }

    @Test("倍速 0.75：恢复 DSP，rate ≈ 0.75")
    func playbackRateBelowOneEnablesTimePitch() {
        let engine = makeEngine()

        engine.setPlaybackRate(0.75)

        #expect(!engine.timePitchNode.auAudioUnit.shouldBypassEffect)
        #expect(abs(engine.timePitchNode.rate - 0.75) < 0.0001)
        #expect(engine.currentPlaybackRate == 0.75)
    }

    @Test("倍速 0.75 → 1.0 往返：bypass 必须回到 true（2026-08-31 失真回归锁）")
    func playbackRateRoundTripRestoresBypass() {
        let engine = makeEngine()

        engine.setPlaybackRate(0.75)
        #expect(!engine.timePitchNode.auAudioUnit.shouldBypassEffect)

        engine.setPlaybackRate(1.0)

        #expect(engine.timePitchNode.auAudioUnit.shouldBypassEffect)
        #expect(engine.timePitchNode.rate == 1.0)
    }

    @Test("SFB 引擎：不变速但记住用户值（currentPlaybackRate 保留 0.75）")
    func playbackRateRetainedOnSFBEngine() {
        let engine = makeEngine()
        engine.usingSFBEngine = true

        // resetSpeedForUnsupportedEngine() 在 speed == 1.0 时是 no-op（默认状态），
        // 这里只断言「用户值被记住」，不对单例做任何写入/还原。
        engine.setPlaybackRate(0.75)

        #expect(engine.currentPlaybackRate == 0.75)
        #expect(!engine.timePitchNode.auAudioUnit.shouldBypassEffect)
    }

    // MARK: - 3. cleanupCurrentPlayback

    @Test("cleanup（SFB 路由）：停 SFB，不碰交叉淡化 deck；停表 + 清解码源")
    func cleanupOnSFBStopsSFBOnly() async {
        let engine = makeEngine()
        let seams = RecordingPlaybackSeams()
        engine.queueSeam = seams
        engine.teardownSeam = seams
        engine.usingSFBEngine = true

        await engine.cleanupCurrentPlayback()

        #expect(seams.calls == [.cancelCompletions, .clearDecoded, .stopTimer, .stopSFB])
        #expect(!engine.isPlaying)
    }

    @Test("cleanup（native 路由）：停两个 deck，不碰 SFB")
    func cleanupOnNativeStopsDecksOnly() async {
        let engine = makeEngine()
        let seams = RecordingPlaybackSeams()
        engine.queueSeam = seams
        engine.teardownSeam = seams
        engine.usingSFBEngine = false

        await engine.cleanupCurrentPlayback()

        #expect(seams.calls == [.cancelCompletions, .clearDecoded, .stopTimer, .stopDecks])
    }

    @Test("cleanup：cancelPendingCompletions 必须先于停 deck / 停 SFB")
    func cleanupCancelsCompletionsBeforeStoppingOutput() async {
        for sfb in [false, true] {
            let engine = makeEngine()
            let seams = RecordingPlaybackSeams()
            engine.queueSeam = seams
            engine.teardownSeam = seams
            engine.usingSFBEngine = sfb

            await engine.cleanupCurrentPlayback()

            guard let cancelIndex = seams.calls.firstIndex(of: .cancelCompletions) else {
                Issue.record("cancelPendingCompletions 未被调用（sfb=\(sfb)）")
                continue
            }
            let stopIndex = sfb
                ? seams.calls.firstIndex(of: .stopSFB)
                : seams.calls.firstIndex(of: .stopDecks)
            guard let stopIndex else {
                Issue.record("停播出口未被调用（sfb=\(sfb)）")
                continue
            }
            #expect(cancelIndex < stopIndex)
        }
    }

    @Test("cleanup：resetTime true 清零播放位置；false 保持原值")
    func cleanupRespectsResetTime() async {
        let engine = makeEngine()
        let seams = RecordingPlaybackSeams()
        engine.queueSeam = seams
        engine.teardownSeam = seams
        engine.playbackTime = 42

        await engine.cleanupCurrentPlayback(resetTime: false)
        #expect(engine.playbackTime == 42)

        await engine.cleanupCurrentPlayback(resetTime: true)
        #expect(engine.playbackTime == 0)
    }

    @Test("cleanup：释放 security-scoped URL 并置 nil")
    func cleanupDropsSecurityScopedURL() async {
        let engine = makeEngine()
        let seams = RecordingPlaybackSeams()
        engine.queueSeam = seams
        engine.teardownSeam = seams
        engine.currentSecurityScopedURL = URL(fileURLWithPath: "/tmp/tingfi-pc-s3-external.flac")

        await engine.cleanupCurrentPlayback()

        #expect(engine.currentSecurityScopedURL == nil)
    }

    @Test("生产实现：stopSFBAudio 转调 SFB 管理器并复位其播放态")
    func stopSFBAudioForwardsToManager() {
        let engine = makeEngine()
        let manager = engine.sfbAudioManager
        manager.isPlaying = true

        engine.stopSFBAudio()

        #expect(!manager.isPlaying)
    }

    // MARK: - 4. 不变量：cleanup 不得 deactivate 音频会话

    /// 选文本守卫而不是「断言会话状态未变」：cleanup 根本不经依赖注入拿会话，
    /// 若将来有人补一行 AVAudioSession.sharedInstance().setActive(false)，任何
    /// 行为断言都拦不住（模拟器上会话状态也测不稳）。直接读源文件把「调用」钉死，
    /// 同时确认注释原文还在——注释是给下一个人看的、最容易在搬运时被删掉。
    @Test("cleanup 源码不得出现 setActive( 调用，且保留 NEVER deactivate 注释")
    func cleanupNeverDeactivatesAudioSession() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiTests/
            .deletingLastPathComponent() // repo root
        let sourceURL = repoRoot.appendingPathComponent("TingFi/Services/PlayerEngine+PlaybackControl.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        guard let start = source.range(of: "func cleanupCurrentPlayback") else {
            Issue.record("未找到 cleanupCurrentPlayback —— 若函数已搬家，请同步更新本守卫")
            return
        }
        let body = String(source[start.lowerBound...])

        #expect(!body.contains("setActive("), "cleanup 内不得调用 AVAudioSession.setActive（iOS 18 后台 30s 挂起）")
        #expect(body.contains("NEVER deactivate session during cleanup"), "禁止 deactivate 的源码注释被删掉了")
    }
}
