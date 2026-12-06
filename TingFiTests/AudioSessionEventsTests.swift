//
//  AudioSessionEventsTests.swift
//  TingFiTests
//
//  覆盖率批次 A：PlayerEngine+AudioSessionEvents（音频会话通知编排层）。
//
//  为什么需要：这一层 100% 由系统通知驱动（中断 / 路由变化 / 媒体服务重置 /
//  引擎重配 / 内存警告），以前 0% 覆盖。每一条改错的用户可见后果都很贵：
//    · 中断 .began 不暂停        → 通话中音乐继续炸麦
//    · 中断 .ended 无条件恢复    → 用户手动暂停后又自己响起来
//    · 拔耳机恢复                → 声音从扬声器外放（iOS 17 拔线=中断）
//    · 引擎重配不处理            → CarPlay 播报后永久静音
//    · 内存警告不释放封面        → 后台被杀
//
//  口径：
//    · 生产代码注册的是 object: nil + userInfo 取 UInt，正是为了可被真通知驱动
//      —— 这里直接 NotificationCenter.post，不打桩。
//    · 断言只看可观察状态迁移（isPlaying / playbackState / playbackTime /
//      三个中断状态位 / 引擎对象是否重建 / play() 出口），不断言私有实现。
//    · PlayerEngine(dependencies:) 注入替身，只用来观察 play() 的出口：
//      「是否恢复播放」= 是否走到了 play() → 冷启动出口。无真实音频设备。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing
@testable import TingFi
import UIKit

// MARK: - 传输依赖替身（只记录出口，不实现播放）

@MainActor
final class RecordingPlaybackStub: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackRoutingControlling {
    private(set) var calls: [String] = []

    // PlaybackAudioGraphControlling
    var isAudioEngineRunning = false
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

    // PlaybackAudioSessionControlling
    func ensureAudioSessionSetup() {}
    func activateAudioSession() throws {}

    // PlaybackTelemetryPublishing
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

    // PlaybackRoutingControlling
    var isColdStartPlayPending = false

    func ensureColdStartPlayback(reason _: String) { calls.append("ensureColdStart") }

    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool {
        calls.append("restoreState")
        return false
    }

    func playViaSFB() throws { calls.append("playViaSFB") }
    func playDecoded() { calls.append("playDecoded") }
    func reloadCurrentTrackThenReplay() { calls.append("reload") }
}

// MARK: - 等待工具

@MainActor
private enum AsyncWait {
    /// 通知处理器在 MainActor Task 里执行，测试要等状态落定（上限 2s，防 flaky）。
    static func until(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

// MARK: - 用例

@MainActor
@Suite(.serialized)
struct AudioSessionEventsTests {
    private func makeEngine() -> (PlayerEngine, RecordingPlaybackStub) {
        let deps = RecordingPlaybackStub()
        let engine = PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: deps,
            audioSession: deps,
            telemetry: deps,
            routing: deps
        ))
        engine.ensureAudioSessionNotificationsSetup()
        return (engine, deps)
    }

    private func postInterruption(
        type: AVAudioSession.InterruptionType,
        options: UInt? = nil
    ) {
        var userInfo: [AnyHashable: Any] = [
            AVAudioSessionInterruptionTypeKey: NSNumber(value: type.rawValue),
        ]
        if let options {
            userInfo[AVAudioSessionInterruptionOptionKey] = NSNumber(value: options)
        }
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: userInfo
        )
    }

    private func postRouteChange(_ reason: AVAudioSession.RouteChangeReason) {
        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: NSNumber(value: reason.rawValue)]
        )
    }

    // MARK: - 注册

    @Test("通知只注册一次：重复调用装配不叠加观察者")
    func setupIsIdempotent() {
        let (engine, _) = makeEngine()
        let afterFirst = engine.notificationObservers.count
        engine.ensureAudioSessionNotificationsSetup()
        engine.ensureAudioSessionNotificationsSetup()

        #expect(engine.hasSetupAudioSessionNotifications)
        // 挡的是「重复注册」：同一中断被处理两次 → 双份暂停/双份恢复。
        #expect(engine.notificationObservers.count == afterFirst)
        #expect(afterFirst >= 5, "装配后应含 5 个音频会话通知（中断/路由/重置/重配/内存）")
    }

    // MARK: - 中断开始

    @Test("中断开始：暂停播放，并把实时位置留在 playbackTime（不从 0 重来）")
    func interruptionBeganPausesAndKeepsPosition() async {
        let (engine, _) = makeEngine()
        // 模拟正在播放：位置 42.5s，lastKnown 缓存新鲜（引擎已停时用兜底值）。
        engine.playbackTime = 42.5
        engine.lastKnownPlaybackPosition = 42.5
        engine.lastKnownPlaybackPositionUpdatedAt = Date()
        engine.isPlaying = true
        engine.playbackState = .playing

        postInterruption(type: .began)

        let settled = await AsyncWait.until { engine.isAudioSessionInterrupted }
        #expect(settled)
        #expect(!engine.isPlaying, "中断开始必须停播")
        #expect(engine.playbackState == .paused)
        // 挡的是「把位置存成 0 / 冻结值」——真实缺陷形状：中断后从头播。
        #expect(engine.playbackTime == 42.5)
        #expect(engine.wasPlayingBeforeInterruption, "必须记住中断前在播，供 .ended 决策")
        #expect(!engine.outputDeviceBecameUnavailable, "新一次中断必须清空设备丢失标记")
    }

    @Test("中断开始：未知类型值不改变任何状态")
    func interruptionBeganIgnoresUnknownType() async {
        let (engine, _) = makeEngine()
        engine.playbackTime = 10
        engine.isPlaying = true
        engine.playbackState = .playing

        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: NSNumber(value: UInt(99))]
        )
        try? await Task.sleep(for: .milliseconds(200))

        // 挡的是「未知类型走进 .began 分支」：系统新增枚举值时静默停播。
        #expect(!engine.isAudioSessionInterrupted)
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
    }

    // MARK: - 中断结束

    @Test("中断结束：没有 shouldResume 选项时绝不自动恢复")
    func interruptionEndedWithoutOptionsDoesNotResume() async {
        let (engine, deps) = makeEngine()
        engine.isAudioSessionInterrupted = true
        engine.wasPlayingBeforeInterruption = true
        engine.playbackState = .paused

        postInterruption(type: .ended, options: nil)
        try? await Task.sleep(for: .milliseconds(200))

        // 挡的是「一律恢复」：用户被通知打断后手动暂停，不该自己响。
        #expect(!engine.isAudioSessionInterrupted)
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(deps.calls.isEmpty, "无 shouldResume 时不得进入 play() 出口")
        #expect(!engine.wasPlayingBeforeInterruption, "标记必须被消费，防止漂到下一次中断")
    }

    @Test("中断结束：shouldResume 且中断前在播 → 走 play() 恢复")
    func interruptionEndedWithShouldResumeResumes() async {
        let (engine, deps) = makeEngine()
        engine.isAudioSessionInterrupted = true
        engine.wasPlayingBeforeInterruption = true
        engine.playbackState = .paused

        postInterruption(
            type: .ended,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )

        let resumed = await AsyncWait.until { deps.calls.contains("ensureColdStart") }
        // 挡的是「来电后永远暂停」：.ended 带 shouldResume 必须重新进入 play()。
        #expect(resumed, "应重新进入 play()（无曲目时落到冷启动出口）")
        #expect(!engine.isAudioSessionInterrupted)
        #expect(!engine.wasPlayingBeforeInterruption)
    }

    @Test("中断结束：playbackTime 已冻结 → 恢复前用 lastKnown 修正位置（不从 0 重来）")
    func interruptionEndedCorrectsFrozenPosition() async {
        let (engine, deps) = makeEngine()
        engine.isAudioSessionInterrupted = true
        engine.wasPlayingBeforeInterruption = true
        engine.isPlaying = false
        engine.playbackState = .paused
        // 后台 0.25s UI timer 不跑 → playbackTime 冻在 0.3s，而引擎缓存的位置是 95s。
        engine.playbackTime = 0.3
        engine.playbackTimeUpdatedAt = Date().addingTimeInterval(-30)
        engine.lastKnownPlaybackPosition = 95
        engine.lastKnownPlaybackPositionUpdatedAt = Date()

        postInterruption(
            type: .ended,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        let resumed = await AsyncWait.until { deps.calls.contains("ensureColdStart") }
        #expect(resumed)

        // 挡的是 2026-08-30 的真机缺陷：冻结的 playbackTime 被当成恢复起点 → 从头播。
        #expect(engine.playbackTime == 95, "恢复前必须用新鲜且明显更大的 lastKnown 修正位置")
    }

    // MARK: - 路由变化 / 拔耳机

    @Test("拔耳机：掉回扬声器时置设备丢失，随后 .ended 即使带 shouldResume 也不恢复")
    func unplugBlocksResumeEvenWithShouldResume() async {
        let (engine, deps) = makeEngine()
        // iOS 17+：拔线先以中断 .began 到达（此时已经不在播），路由随后到。
        engine.isAudioSessionInterrupted = true
        engine.wasPlayingBeforeInterruption = true
        engine.playbackState = .paused
        engine.isPlaying = false

        postRouteChange(.oldDeviceUnavailable)
        let flagged = await AsyncWait.until { engine.outputDeviceBecameUnavailable }
        #expect(flagged, "掉回本机扬声器必须置「设备丢失」位（模拟器无外接路由）")

        postInterruption(
            type: .ended,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        try? await Task.sleep(for: .milliseconds(200))

        // 挡的是 2026-09 的真机缺陷：拔耳机后 .ended 的 shouldResume 被当真 → 扬声器外放。
        #expect(!engine.isPlaying, "设备丢失时不得自动恢复")
        #expect(engine.playbackState == .paused)
        #expect(deps.calls.isEmpty)
        #expect(!engine.outputDeviceBecameUnavailable, "标记随本次中断消费")
    }

    @Test("路由变化：非 oldDeviceUnavailable 不置设备丢失、不暂停")
    func routeChangeOtherReasonsAreIgnored() async {
        let (engine, _) = makeEngine()
        engine.isPlaying = true
        engine.playbackState = .playing

        postRouteChange(.newDeviceAvailable)
        try? await Task.sleep(for: .milliseconds(200))

        // 挡的是「任何路由变化都暂停」：插上耳机 / CarPlay 连上就停播。
        #expect(!engine.outputDeviceBecameUnavailable)
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
    }

    // MARK: - 媒体服务重置

    @Test("媒体服务重置：重建引擎与节点对象（不复用已 detach 的旧图）")
    func mediaServicesResetRebuildsGraph() async {
        let (engine, _) = makeEngine()
        let oldEngineID = ObjectIdentifier(engine.audioEngine)
        let oldPlayerID = ObjectIdentifier(engine.playerNode)

        NotificationCenter.default.post(
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )

        let rebuilt = await AsyncWait.until { ObjectIdentifier(engine.audioEngine) != oldEngineID }
        // 挡的是「重置后继续用旧节点」：引擎已废，节点静默不出声。
        #expect(rebuilt, "媒体服务重置必须换新的 AVAudioEngine")
        #expect(ObjectIdentifier(engine.playerNode) != oldPlayerID)
        #expect(!engine.audioEngine.isRunning)
    }

    // MARK: - 引擎重配

    @Test("引擎重配：不是本引擎的通知直接忽略")
    func engineConfigurationChangeIgnoresForeignEngine() async {
        let (engine, deps) = makeEngine()
        engine.isPlaying = true
        engine.playbackState = .playing
        // 必须活到断言结束：通知不持有 object，提前释放会让新对象复用同一地址
        // → ObjectIdentifier 误判成「本引擎」（测试假阳性）。
        let foreignEngine = AVAudioEngine()

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: foreignEngine
        )
        try? await Task.sleep(for: .milliseconds(300))

        // 挡的是「按通知无差别重起」：SFB / 别的引擎重配把本引擎的播放打断。
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
        #expect(deps.calls.isEmpty)
    }

    @Test("引擎重配：中断处理中不回重起（恢复权归 .ended）")
    func engineConfigurationChangeIgnoredDuringInterruption() async {
        let (engine, deps) = makeEngine()
        engine.isPlaying = true
        engine.playbackState = .playing
        engine.isAudioSessionInterrupted = true

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: engine.audioEngine
        )
        try? await Task.sleep(for: .milliseconds(300))

        // 挡的是「中断与重配两条恢复路径打架」：双份 play() → 双排段 / 位置错乱。
        #expect(engine.isPlaying)
        #expect(deps.calls.isEmpty)
        #expect(engine.engineConfigurationRecoveryTask == nil)
    }

    @Test("引擎重配：本引擎在播 → 保位暂停后重新进入 play()")
    func engineConfigurationChangeRestartsPlayback() async {
        let (engine, deps) = makeEngine()
        engine.playbackTime = 30
        engine.isPlaying = true
        engine.playbackState = .playing

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: engine.audioEngine
        )
        // 合并窗 150ms 后才会动手：先确认任务已登记（去抖靠这个标记）。
        let scheduled = await AsyncWait.until { engine.engineConfigurationRecoveryTask != nil }
        #expect(scheduled)

        let restarted = await AsyncWait.until { deps.calls.contains("ensureColdStart") }
        // 挡的是「硬件重配后永久静音」：必须从保存位置重新起播。
        #expect(restarted)
        #expect(engine.playbackTime == 30, "重起位置必须是当前播放位置")
        #expect(engine.playbackState == .paused)
        let cleaned = await AsyncWait.until { engine.engineConfigurationRecoveryTask == nil }
        #expect(cleaned, "恢复任务标记必须复位，否则后续重配永远被忽略")
    }

    // MARK: - 内存警告

    @Test("内存警告：释放封面缓存（id 与对象一起清）")
    func memoryWarningDropsArtworkCache() async {
        let (engine, _) = makeEngine()
        engine.cachedArtwork = PlayerEngine.placeholderArtwork
        engine.cachedArtworkTrackId = "track-1"

        NotificationCenter.default.post(
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )

        let cleared = await AsyncWait.until { engine.cachedArtworkTrackId == nil }
        // 挡的是「只清 id 不清图」：MPMediaItemArtwork 仍被强引用，内存压力不降。
        #expect(cleared)
        #expect(engine.cachedArtwork == nil)
    }

    // MARK: - 中断结束：其余「不许恢复」的判据（R3-A）

    @Test("中断结束：中断前不是播放态（用户手动暂停）→ 即使带 shouldResume 也不恢复")
    func interruptionEndedAfterManualPauseDoesNotResume() async {
        let (engine, deps) = makeEngine()
        engine.isAudioSessionInterrupted = true
        // 用户在被中断前就已手动暂停：wasPlayingBefore = false。
        engine.wasPlayingBeforeInterruption = false
        engine.isPlaying = false
        engine.playbackState = .paused
        engine.playbackTime = 18

        postInterruption(
            type: .ended,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        try? await Task.sleep(for: .milliseconds(200))

        // 挡的是「只看 shouldResume 不看中断前状态」：用户主动暂停的歌被系统自己放起来。
        #expect(deps.calls.isEmpty, "中断前未在播时不得进入 play() 出口")
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.playbackTime == 18, "不恢复时也必须保留暂停位置")
    }

    @Test("中断结束：状态已是 playing（别处已恢复）→ 不重复 play")
    func interruptionEndedWhenAlreadyPlayingDoesNotDoublePlay() async {
        let (engine, deps) = makeEngine()
        engine.isAudioSessionInterrupted = true
        engine.wasPlayingBeforeInterruption = true
        // 另一条恢复路径已把状态拉回播放中：resumeAllowed 要求 state == .paused。
        engine.isPlaying = true
        engine.playbackState = .playing

        postInterruption(
            type: .ended,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        try? await Task.sleep(for: .milliseconds(200))

        // 挡的是「重复进 play()」：双份排段 → 同一片段播两遍 / 位置错乱。
        #expect(deps.calls.isEmpty)
        // 当前实现：非恢复分支一律把状态收敛到暂停（不留下「playing 但没在播」的幻觉态）。
        #expect(engine.playbackState == .paused)
    }

    @Test("中断开始（SFB 引擎）：走 SFB 停引擎分支，状态归暂停")
    func interruptionBeganStopsSFBEngine() async {
        let (engine, _) = makeEngine()
        engine.usingSFBEngine = true
        engine.isPlaying = true
        engine.playbackState = .playing
        engine.playbackTime = 12
        engine.lastKnownPlaybackPosition = 12
        engine.lastKnownPlaybackPositionUpdatedAt = Date()

        postInterruption(type: .began)

        let settled = await AsyncWait.until { engine.isAudioSessionInterrupted }
        #expect(settled)
        // 挡的是「只停原生引擎、SFB 引擎继续占着硬件」：通话中音乐继续出声。
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.wasPlayingBeforeInterruption)
    }

    @Test("中断开始：本来就没在播 → 只置中断位，不记「中断前在播」")
    func interruptionBeganWhenPausedKeepsPosition() async {
        let (engine, _) = makeEngine()
        engine.isPlaying = false
        engine.playbackState = .paused
        engine.playbackTime = 33

        postInterruption(type: .began)

        let settled = await AsyncWait.until { engine.isAudioSessionInterrupted }
        #expect(settled)
        // 挡的是「无条件记 wasPlayingBefore」：手动暂停的歌在中断结束后自己响。
        #expect(!engine.wasPlayingBeforeInterruption)
        #expect(!engine.isPlaying)
        #expect(engine.playbackTime == 33, "暂停中的位置不得被中断清零")
    }

    // MARK: - 引擎重配：合并窗的取消与跳过条件（R3-A）

    @Test("引擎重配：合并窗内被取消 → 不重起播放，任务标记复位")
    func engineConfigurationChangeCancelledBeforeRecovery() async {
        let (engine, deps) = makeEngine()
        engine.playbackTime = 30
        engine.isPlaying = true
        engine.playbackState = .playing

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: engine.audioEngine
        )
        let scheduled = await AsyncWait.until { engine.engineConfigurationRecoveryTask != nil }
        #expect(scheduled)

        // 切歌/停止会在合并窗内取消恢复任务（cancelEngineConfigurationRecovery）。
        engine.cancelEngineConfigurationRecovery()
        try? await Task.sleep(for: .milliseconds(400))

        // 挡的是「取消后照样 play()」：用户已切走的歌在 150ms 后又被拉起来。
        #expect(deps.calls.isEmpty)
        #expect(engine.playbackState == .playing)
        #expect(engine.engineConfigurationRecoveryTask == nil)
    }

    @Test("引擎重配：SFB 引擎与未播放时都不登记恢复任务")
    func engineConfigurationChangeSkipsSFBAndIdle() async {
        let (sfbEngine, sfbDeps) = makeEngine()
        sfbEngine.usingSFBEngine = true
        sfbEngine.isPlaying = true
        sfbEngine.playbackState = .playing

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: sfbEngine.audioEngine
        )
        try? await Task.sleep(for: .milliseconds(300))
        // 挡的是「SFB 自管引擎却被当成原生引擎重起」：双引擎抢音频硬件。
        #expect(sfbEngine.engineConfigurationRecoveryTask == nil)
        #expect(sfbDeps.calls.isEmpty)

        let (idleEngine, idleDeps) = makeEngine()
        idleEngine.isPlaying = false
        idleEngine.playbackState = .paused

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: idleEngine.audioEngine
        )
        try? await Task.sleep(for: .milliseconds(300))
        // 挡的是「没在播也重起」：暂停中的歌被硬件通知自己播起来。
        #expect(idleEngine.engineConfigurationRecoveryTask == nil)
        #expect(idleDeps.calls.isEmpty)
        #expect(idleEngine.playbackState == .paused)
    }

    @Test("引擎重配：合并窗内曲目已换 → 放弃恢复（不为旧曲排段）")
    func engineConfigurationChangeAbortsWhenTrackChanged() async {
        let (engine, deps) = makeEngine()
        let original = Track(stableId: "cov-r3a-a", title: "A", path: "/tmp/cov-r3a-a.flac")
        engine.currentTrack = original
        engine.isPlaying = true
        engine.playbackState = .playing
        engine.playbackTime = 30

        NotificationCenter.default.post(
            name: .AVAudioEngineConfigurationChange,
            object: engine.audioEngine
        )
        let scheduled = await AsyncWait.until { engine.engineConfigurationRecoveryTask != nil }
        #expect(scheduled)

        // 合并窗内切到另一首：恢复任务必须按「代际 + 曲目」放弃。
        engine.currentTrack = Track(stableId: "cov-r3a-b", title: "B", path: "/tmp/cov-r3a-b.flac")
        try? await Task.sleep(for: .milliseconds(400))

        // 挡的是「按旧曲恢复」：切歌后把上一首重新排进引擎 → 双曲混播。
        #expect(deps.calls.isEmpty)
        #expect(engine.playbackState == .playing)
        #expect(engine.currentTrack?.stableId == "cov-r3a-b")
    }
}
