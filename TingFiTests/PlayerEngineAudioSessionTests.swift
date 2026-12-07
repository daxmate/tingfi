//
//  PlayerEngineAudioSessionTests.swift
//  TingFiTests
//
//  Q7-2 B3：AudioSession 家族（PlayerEngine+AudioSession / +AudioSessionEvents）
//  的副作用出口与分支回归。
//
//  为什么需要：会话配置直接调 AVAudioSession、通知装配直接注册 NotificationCenter、
//  引擎重配靠 Task.sleep 合并窗口 —— 模拟器测试既不该改真实会话，也不该注册真实通知、
//  等真实定时器。B3 把这些出口收进 PlayerEngineDependencies（audioSessionDevice /
//  audioSessionNotifications / work），这里用同步替身驱动每条分支，断言「走到了哪个
//  出口 + 引擎状态」，不复制会话实现。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing
@testable import TingFi
import UIKit

// MARK: - 替身

private enum B3TestError: Error {
    case injected
}

/// 会话硬件替身：记录每次调用，可按调用名注入失败；读值全部由测试控制。
final class B3FakeAudioSession: AudioSessionDeviceControlling, @unchecked Sendable {
    var category: AVAudioSession.Category = .ambient
    var mode: AVAudioSession.Mode = .default
    var sampleRate: Double = 44_100
    var isOtherAudioPlaying = false
    var routeOutputPortTypes: [AVAudioSession.Port] = [.builtInSpeaker]

    /// 调用名以该前缀开头即抛出（模拟 XPC 失败）。
    var failingCall: String?

    private let lock = NSLock()
    private var callsStorage: [String] = []

    var calls: [String] { lock.withLock { callsStorage } }

    private func record(_ call: String) throws {
        lock.withLock { callsStorage.append(call) }
        if let failingCall, call.hasPrefix(failingCall) {
            throw B3TestError.injected
        }
    }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options _: AVAudioSession.CategoryOptions
    ) throws {
        try record("setCategory:\(Self.label(category)):\(Self.label(mode))")
    }

    func setActive(_ active: Bool, options _: AVAudioSession.SetActiveOptions) throws {
        try record("setActive:\(active)")
    }

    func setPreferredIOBufferDuration(_ duration: TimeInterval) throws {
        try record("setPreferredIOBufferDuration:\(duration)")
    }

    func setPreferredSampleRate(_ sampleRate: Double) throws {
        try record("setPreferredSampleRate:\(sampleRate)")
    }

    private static func label(_ category: AVAudioSession.Category) -> String {
        switch category {
        case .playback: "playback"
        case .ambient: "ambient"
        default: "other"
        }
    }

    private static func label(_ mode: AVAudioSession.Mode) -> String {
        switch mode {
        case .default: "default"
        case .videoChat: "videoChat"
        default: "other"
        }
    }
}

/// 通知中心替身：只记录注册名与 token，不碰真实 NotificationCenter。
final class B3FakeNotifications: AudioSessionNotificationRegistering {
    private(set) var names: [Notification.Name] = []
    private(set) var tokens: [NSObjectProtocol] = []
    private(set) var removed: [NSObjectProtocol] = []

    func addObserver(
        forName name: Notification.Name,
        handler _: @escaping @Sendable (Notification) -> Void
    ) -> NSObjectProtocol {
        names.append(name)
        let token = NSObject()
        tokens.append(token)
        return token
    }

    func removeObserver(_ token: NSObjectProtocol) {
        removed.append(token)
    }
}

/// 后台执行 / 延时替身：内联执行工作；sleep 可开门/关门，用来做合并窗口与取消。
final class B3FakeWork: PlaybackWorkScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var runCountStorage = 0
    private var sleepRequestsStorage: [Int] = []
    private var gateOpen = true
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var runCount: Int { lock.withLock { runCountStorage } }
    var sleepRequests: [Int] { lock.withLock { sleepRequestsStorage } }

    func blockSleeps(_ blocked: Bool) {
        lock.withLock { gateOpen = !blocked }
    }

    func runOffMain(_ work: @escaping @Sendable () -> Void) async {
        lock.withLock { runCountStorage += 1 }
        work()
    }

    func sleep(milliseconds: Int) async throws {
        try Task.checkCancellation()
        let shouldWait = lock.withLock { () -> Bool in
            sleepRequestsStorage.append(milliseconds)
            return !gateOpen
        }
        guard shouldWait else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if gateOpen { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        try Task.checkCancellation()
    }

    func openGate() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            gateOpen = true
            let pending = waiters
            waiters.removeAll()
            return pending
        }
        for waiter in pending { waiter.resume() }
    }
}

// MARK: - 装置

@MainActor
struct B3Harness {
    let engine: PlayerEngine
    let device: B3FakeAudioSession
    let notifications: B3FakeNotifications
    let work: B3FakeWork
    let telemetry: B2FakeTelemetry

    /// 「原生在播、可从 12s 恢复」的现场：引擎重配恢复走 resumeFromPause 分支。
    func primeNativePlayback() throws {
        engine.currentTrack = makeTrack("cfg")
        engine.usingSFBEngine = false
        engine.audioFile = try B2AudioFixture.makeFile(frames: 441_000)
        engine.duration = 100
        engine.playbackTime = 12
        engine.playbackState = .paused
        engine.isPlaying = true
    }

    init() {
        let device = B3FakeAudioSession()
        let notifications = B3FakeNotifications()
        let work = B3FakeWork()
        let telemetry = B2FakeTelemetry()
        let decks = B2FakeDecks()
        engine = PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: B2FakeAudioGraph(),
            audioSession: B2FakeAudioSession(),
            telemetry: telemetry,
            routing: B2FakeRouting(),
            decks: decks,
            timers: B2FakeTimers(),
            clock: B2FakeClock(),
            audioSessionDevice: device,
            audioSessionNotifications: notifications,
            work: work
        ))
        self.device = device
        self.notifications = notifications
        self.work = work
        self.telemetry = telemetry
    }
}

@MainActor
private func makeTrack(_ id: String, sampleRate: Int? = nil) -> Track {
    Track(stableId: id, title: id, sampleRate: sampleRate, path: "/tmp/\(id).flac")
}

@MainActor
private func makeFormat(_ sampleRate: Double = 44_100) -> AVAudioFormat {
    AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
}

@MainActor
private func waitUntil(_ condition: () -> Bool, limit: Int = 2_000) async {
    for _ in 0 ..< limit {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("条件在 \(limit) 次 yield 后仍未满足")
}

// MARK: - 会话配置

@MainActor
@Suite(.serialized)
struct PlayerEngineAudioSessionTests {
    @Test("首次装配：非 CarPlay 落 playback/default，并设 23ms 缓冲")
    func setupConfiguresPlaybackOnColdStart() {
        let h = B3Harness()

        h.engine.ensureAudioSessionSetup()

        #expect(h.device.calls == ["setCategory:playback:default", "setPreferredIOBufferDuration:0.023"])
        #expect(h.engine.hasSetupAudioSession)
    }

    @Test("装配幂等：已装配后不再触碰会话")
    func setupIsIdempotent() {
        let h = B3Harness()

        h.engine.ensureAudioSessionSetup()
        h.engine.ensureAudioSessionSetup()

        #expect(h.device.calls.count == 2)
    }

    @Test("已是 playback/default：不重设 category，但仍设缓冲")
    func setupSkipsCategoryWhenAlreadyPlaybackDefault() {
        let h = B3Harness()
        h.device.category = .playback
        h.device.mode = .default

        h.engine.ensureAudioSessionSetup()

        #expect(h.device.calls == ["setPreferredIOBufferDuration:0.023"])
    }

    @Test("CarPlay + 已 playback：保留 CarPlay 的 mode/options，不设缓冲")
    func setupKeepsCarPlayConfiguration() {
        let h = B3Harness()
        h.device.category = .playback
        h.device.mode = .videoChat
        h.device.routeOutputPortTypes = [.carAudio]

        h.engine.ensureAudioSessionSetup()

        #expect(h.device.calls.isEmpty)
    }

    @Test("CarPlay + 非 playback：仍重设 category，但不设缓冲")
    func setupReconfiguresCategoryOnCarPlay() {
        let h = B3Harness()
        h.device.category = .ambient
        h.device.routeOutputPortTypes = [.carAudio]

        h.engine.ensureAudioSessionSetup()

        #expect(h.device.calls == ["setCategory:playback:default"])
    }

    @Test("激活：先按需配置再 setActive(true)")
    func activateConfiguresThenActivates() throws {
        let h = B3Harness()

        try h.engine.activateAudioSession()

        #expect(h.device.calls == [
            "setCategory:playback:default",
            "setPreferredIOBufferDuration:0.023",
            "setActive:true",
        ])
    }

    @Test("激活：已就绪会话只做 setActive(true)")
    func activateSkipsReadySessionConfiguration() throws {
        let h = B3Harness()
        h.device.category = .playback

        try h.engine.activateAudioSession()

        #expect(h.device.calls == ["setActive:true"])
    }

    @Test("激活：配置失败向上抛，且不再激活")
    func activatePropagatesConfigurationFailure() {
        let h = B3Harness()
        h.device.failingCall = "setCategory"

        #expect(throws: B3TestError.self) {
            try h.engine.activateAudioSession()
        }
        #expect(h.device.calls.contains("setActive:true") == false)
    }

    // MARK: - 原生重置 / 采样率配置

    @Test("原生重置：后台出口按序停用→类别→采样率→缓冲→激活")
    func resetRunsOffMainInOriginalOrder() async {
        let h = B3Harness()

        await h.engine.resetAudioSessionForNative()

        #expect(h.work.runCount == 1)
        #expect(h.device.calls == [
            "setActive:false",
            "setCategory:playback:default",
            "setPreferredSampleRate:44100.0",
            "setPreferredIOBufferDuration:0.02",
            "setActive:true",
        ])
    }

    @Test("原生重置：中途失败只记录并停止后续步骤（不抛出）")
    func resetSwallowsFailure() async {
        let h = B3Harness()
        h.device.failingCall = "setPreferredSampleRate"

        await h.engine.resetAudioSessionForNative()

        #expect(h.device.calls.contains("setActive:true") == false)
        #expect(h.device.calls.last == "setPreferredSampleRate:44100.0")
    }

    @Test("采样率差异 >1：设置首选采样率并激活会话")
    func configureAppliesSampleRateChange() async {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("hi-res", sampleRate: 96_000)
        h.device.sampleRate = 44_100

        await h.engine.configureAudioSession(for: makeFormat(96_000))

        #expect(h.work.runCount == 1)
        #expect(h.device.calls == ["setPreferredSampleRate:96000.0", "setActive:true"])
    }

    @Test("采样率差异 ≤1：不动会话（省掉阻塞 XPC）")
    func configureSkipsNegligibleRateDifference() async {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("cd", sampleRate: 44_100)
        h.device.sampleRate = 44_100.5

        await h.engine.configureAudioSession(for: makeFormat(44_100))

        #expect(h.work.runCount == 1)
        #expect(h.device.calls.isEmpty)
    }

    @Test("曲目缺采样率信息：不动会话")
    func configureSkipsWithoutTrackSampleRate() async {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("unknown")

        await h.engine.configureAudioSession(for: makeFormat(48_000))

        #expect(h.device.calls.isEmpty)
    }

    @Test("CarPlay：保持硬件采样率，不改会话")
    func configureKeepsCarPlayHardwareRate() async {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("hi-res", sampleRate: 96_000)
        h.device.sampleRate = 48_000
        h.device.routeOutputPortTypes = [.carAudio]

        await h.engine.configureAudioSession(for: makeFormat(96_000))

        #expect(h.device.calls.isEmpty)
    }

    @Test("配置失败：只记录，不抛出")
    func configureSwallowsFailure() async {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("hi-res", sampleRate: 96_000)
        h.device.failingCall = "setPreferredSampleRate"

        await h.engine.configureAudioSession(for: makeFormat(96_000))

        #expect(h.device.calls.contains("setActive:true") == false)
    }

    // MARK: - 通知装配与注销

    @Test("通知装配：五个系统回调各注册一次，重复调用不重复注册")
    func notificationSetupRegistersFiveAndIsIdempotent() {
        let h = B3Harness()
        let baseline = h.engine.notificationObservers.count

        h.engine.ensureAudioSessionNotificationsSetup()
        h.engine.ensureAudioSessionNotificationsSetup()

        #expect(h.notifications.names == [
            AVAudioSession.interruptionNotification,
            AVAudioSession.routeChangeNotification,
            AVAudioSession.mediaServicesWereResetNotification,
            Notification.Name.AVAudioEngineConfigurationChange,
            UIApplication.didReceiveMemoryWarningNotification,
        ])
        #expect(h.engine.notificationObservers.count == baseline + 5)
    }

    @Test("通知注销：全部 token 交给注入中心并清空本地登记")
    func notificationRemovalGoesThroughContract() {
        let h = B3Harness()
        h.engine.ensureAudioSessionNotificationsSetup()
        let registered = h.engine.notificationObservers.count

        h.engine.removeAudioSessionNotificationObservers()

        #expect(h.notifications.removed.count == registered)
        #expect(h.engine.notificationObservers.isEmpty)
    }

    // MARK: - 打断

    @Test("打断开始：停播并保存位置，不注销会话")
    func interruptionBeginPausesAndSavesPosition() {
        let h = B3Harness()
        h.engine.isPlaying = true
        h.engine.playbackState = .playing
        h.engine.playbackTime = 42
        h.engine.playbackTimeUpdatedAt = Date()
        h.engine.lastKnownPlaybackPosition = 0

        h.engine.processAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.began.rawValue,
            optionsValue: nil
        )

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
        #expect(h.engine.isAudioSessionInterrupted)
        #expect(h.engine.wasPlayingBeforeInterruption)
        #expect(h.engine.playbackTime == 42)
        #expect(h.device.calls.isEmpty, "中断开始由系统接管会话，绝不主动停用")
    }

    @Test("打断开始：原本暂停则不改播放态与位置")
    func interruptionBeginKeepsPausedState() {
        let h = B3Harness()
        h.engine.isPlaying = false
        h.engine.playbackState = .paused
        h.engine.playbackTime = 42

        h.engine.processAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.began.rawValue,
            optionsValue: nil
        )

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
        #expect(h.engine.wasPlayingBeforeInterruption == false)
        #expect(h.engine.playbackTime == 42)
    }

    @Test("打断类型非法：直接忽略")
    func interruptionUnknownTypeIsIgnored() {
        let h = B3Harness()
        h.engine.isPlaying = true

        h.engine.processAudioSessionInterruption(typeValue: 999, optionsValue: nil)

        #expect(h.engine.isAudioSessionInterrupted == false)
        #expect(h.engine.isPlaying)
        #expect(h.device.calls.isEmpty)
    }

    @Test("打断结束：无 shouldResume 不自动恢复，但重激活会话")
    func interruptionEndWithoutResumeReactivateOnly() {
        let h = B3Harness()
        h.engine.isAudioSessionInterrupted = true
        h.engine.wasPlayingBeforeInterruption = true
        h.engine.playbackState = .paused
        h.engine.playbackTime = 30

        h.engine.processAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.ended.rawValue,
            optionsValue: 0
        )

        #expect(h.engine.isAudioSessionInterrupted == false)
        #expect(h.engine.wasPlayingBeforeInterruption == false)
        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
        #expect(h.device.calls == ["setActive:true"])
    }

    @Test("打断结束：shouldResume + 之前在播 → 自动恢复")
    func interruptionEndResumesWhenAllowed() {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("resume")
        h.engine.usingSFBEngine = true
        h.engine.isAudioSessionInterrupted = true
        h.engine.wasPlayingBeforeInterruption = true
        h.engine.playbackState = .paused
        h.engine.playbackTime = 30
        h.engine.playbackTimeUpdatedAt = Date()

        h.engine.processAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.ended.rawValue,
            optionsValue: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )

        #expect(h.engine.isPlaying)
        #expect(h.telemetry.calls.contains("startTimer"))
        #expect(h.device.calls == ["setActive:true"])
    }

    @Test("打断结束：设备已拔出 → 即使 shouldResume 也不恢复")
    func interruptionEndDoesNotResumeAfterUnplug() {
        let h = B3Harness()
        h.engine.currentTrack = makeTrack("unplug")
        h.engine.usingSFBEngine = true
        h.engine.isAudioSessionInterrupted = true
        h.engine.wasPlayingBeforeInterruption = true
        h.engine.outputDeviceBecameUnavailable = true
        h.engine.playbackState = .paused

        h.engine.processAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.ended.rawValue,
            optionsValue: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.outputDeviceBecameUnavailable == false, "标志必须被消费，不能泄漏到下次中断")
    }

    // MARK: - 路由变化

    @Test("拔出设备回扬声器：暂停并标记设备不可用")
    func routeChangeToSpeakerPauses() {
        let h = B3Harness()
        h.engine.isPlaying = true
        h.engine.playbackState = .playing
        h.device.routeOutputPortTypes = [.builtInSpeaker]

        h.engine.processAudioSessionRouteChange(reason: .oldDeviceUnavailable)

        #expect(h.engine.outputDeviceBecameUnavailable)
        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
    }

    @Test("拔出设备但仍在外部输出（车机/蓝牙）：不暂停")
    func routeChangeOnExternalOutputKeepsPlaying() {
        let h = B3Harness()
        h.engine.isPlaying = true
        h.engine.playbackState = .playing
        h.device.routeOutputPortTypes = [.bluetoothA2DP]

        h.engine.processAudioSessionRouteChange(reason: .oldDeviceUnavailable)

        #expect(h.engine.outputDeviceBecameUnavailable == false)
        #expect(h.engine.isPlaying)
        #expect(h.engine.playbackState == .playing)
    }

    @Test("路由输出为空：视为回到扬声器并暂停")
    func routeChangeWithEmptyOutputsPauses() {
        let h = B3Harness()
        h.engine.isPlaying = true
        h.device.routeOutputPortTypes = []

        h.engine.processAudioSessionRouteChange(reason: .oldDeviceUnavailable)

        #expect(h.engine.outputDeviceBecameUnavailable)
        #expect(h.engine.isPlaying == false)
    }

    @Test("其他路由原因：不改播放态")
    func routeChangeOtherReasonIsIgnored() {
        let h = B3Harness()
        h.engine.isPlaying = true
        h.engine.playbackState = .playing

        h.engine.processAudioSessionRouteChange(reason: .newDeviceAvailable)

        #expect(h.engine.outputDeviceBecameUnavailable == false)
        #expect(h.engine.isPlaying)
    }

    // MARK: - 引擎重配

    @Test("引擎重配：非本引擎 / SFB 路由 / 未在播 / 打断中都不重启")
    func engineConfigurationGuards() {
        let h = B3Harness()
        h.engine.isPlaying = true
        let ownEngine = h.engine.audioEngine
        let ownID = ObjectIdentifier(ownEngine)

        // 外部引擎必须保持存活：只用 ObjectIdentifier 做比较，编译器可提前释放临时对象，
        // 地址一旦被 lazy audioEngine 复用就会误判成「本引擎」。
        let foreignEngine = AVAudioEngine()
        withExtendedLifetime(foreignEngine) {
            h.engine.processEngineConfigurationChange(ObjectIdentifier(foreignEngine))
        }
        #expect(h.engine.engineConfigurationRecoveryTask == nil)

        h.engine.usingSFBEngine = true
        h.engine.processEngineConfigurationChange(ownID)
        #expect(h.engine.engineConfigurationRecoveryTask == nil)

        h.engine.usingSFBEngine = false
        h.engine.isPlaying = false
        h.engine.processEngineConfigurationChange(ownID)
        #expect(h.engine.engineConfigurationRecoveryTask == nil)

        h.engine.isPlaying = true
        h.engine.isAudioSessionInterrupted = true
        h.engine.processEngineConfigurationChange(ownID)
        #expect(h.engine.engineConfigurationRecoveryTask == nil)
    }

    @Test("引擎重配：经注入的延时窗口后按保存位置重启播放")
    func engineConfigurationRestartsAfterDelay() async throws {
        let h = B3Harness()
        try h.primeNativePlayback()

        h.engine.processEngineConfigurationChange(ObjectIdentifier(h.engine.audioEngine))
        await h.engine.engineConfigurationRecoveryTask?.value

        #expect(h.work.sleepRequests == [150])
        #expect(h.engine.isPlaying)
        #expect(h.telemetry.calls.contains("startTimer"))
        #expect(h.engine.playbackTime == 12)
        #expect(h.engine.engineConfigurationRecoveryTask == nil)
    }

    @Test("引擎重配：恢复任务在途时合并后续通知")
    func engineConfigurationCoalescesNotifications() async throws {
        let h = B3Harness()
        h.work.blockSleeps(true)
        try h.primeNativePlayback()

        h.engine.processEngineConfigurationChange(ObjectIdentifier(h.engine.audioEngine))
        await waitUntil { h.work.sleepRequests.count == 1 }
        h.engine.processEngineConfigurationChange(ObjectIdentifier(h.engine.audioEngine))
        #expect(h.work.sleepRequests.count == 1)

        let task = h.engine.engineConfigurationRecoveryTask
        h.work.openGate()
        await task?.value
        #expect(h.engine.isPlaying)
    }

    @Test("引擎重配：换曲（代次变化）后放弃恢复")
    func engineConfigurationAbandonsAfterTrackChange() async throws {
        let h = B3Harness()
        h.work.blockSleeps(true)
        try h.primeNativePlayback()

        h.engine.processEngineConfigurationChange(ObjectIdentifier(h.engine.audioEngine))
        await waitUntil { h.work.sleepRequests.count == 1 }
        h.engine.loadGeneration.begin()
        let task = h.engine.engineConfigurationRecoveryTask
        h.work.openGate()
        await task?.value

        #expect(h.telemetry.calls.contains("startTimer") == false)
    }

    @Test("引擎重配：取消后不再重启")
    func engineConfigurationCancelStopsRestart() async throws {
        let h = B3Harness()
        h.work.blockSleeps(true)
        try h.primeNativePlayback()

        h.engine.processEngineConfigurationChange(ObjectIdentifier(h.engine.audioEngine))
        let task = h.engine.engineConfigurationRecoveryTask
        h.engine.cancelEngineConfigurationRecovery()
        h.work.openGate()
        await task?.value

        #expect(h.engine.engineConfigurationRecoveryTask == nil)
        #expect(h.telemetry.calls.contains("startTimer") == false)
    }

    // MARK: - 内存告警

    @Test("内存告警：清封面缓存；播放中不动音频资源")
    func memoryWarningKeepsEngineWhilePlaying() {
        let h = B3Harness()
        h.engine.cachedArtworkTrackId = "art"
        h.engine.isPlaying = true

        h.engine.processMemoryWarning()

        #expect(h.engine.cachedArtworkTrackId == nil)
        #expect(h.engine.cachedArtwork == nil)
        #expect(h.engine.isPlaying)
    }

    @Test("内存告警：空闲时停引擎与两个 deck")
    func memoryWarningStopsEngineWhenIdle() {
        let h = B3Harness()
        h.engine.cachedArtworkTrackId = "art"
        h.engine.isPlaying = false
        h.engine.isLoadingTrack = false

        h.engine.processMemoryWarning()

        #expect(h.engine.cachedArtworkTrackId == nil)
        #expect(h.engine.audioEngine.isRunning == false)
        #expect(h.engine.playerNode.isPlaying == false)
        #expect(h.engine.deckBNode.isPlaying == false)
    }
}
