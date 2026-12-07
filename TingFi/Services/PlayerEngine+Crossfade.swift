//
//  PlayerEngine+Crossfade.swift
//
//  两端原生播放路径的交叉淡化双 deck 接线（批 2 iOS / 批 3 macOS）。
//  口径见 CrossfadeModels.swift 文件头（默认关 / 仅 native 同格式 / 手动 0.4s /
//  单曲循环与睡眠定时禁用 / 与 gapless 互斥）。图：deckA/B → deckGain(EQ bypass,
//  globalGain) → fadeMixer → timePitch → 用户 EQ → mainMixer；淡化只动 deckGain，
//  不碰 mainMixer.outputVolume（被 macOS 音量与睡眠淡出占用）。
//
import AVFoundation
import Foundation

// MARK: - 注入出口（Q7 第二阶段 B2）

/// 双 deck 音频出口：节点起停 / 排段 / 增益 / node 时间。
///
/// 收口原因同 play() 传输层：交叉淡化与 gapless 排段直接操作 AVAudioPlayerNode，
/// CI 模拟器没有音频设备也造不出已挂载节点 —— 把「节点操作」抽成协议后，测试
/// 注入替身即可真实执行状态机与分支判定。
@MainActor
protocol PlaybackDeckControlling: AnyObject {
    /// 引擎是否在运行（只读，不启动）。
    var isAudioEngineRunning: Bool { get }
    /// 当前出声 deck 的节点是否在播放。
    var isActiveDeckPlaying: Bool { get }
    /// 停掉并复位指定 deck。
    func stopAndResetDeck(_ deck: CrossfadeDeck)
    /// 播放指定 deck 的节点。
    func playDeck(_ deck: CrossfadeDeck)
    /// 在指定 deck 排一段（完成时机 = `.dataPlayedBack`）。
    func scheduleDeckSegment(
        _ deck: CrossfadeDeck,
        file: AVAudioFile,
        startingFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        completion: @escaping @Sendable () -> Void
    )
    /// 指定 deck 的淡化增益（dB）。
    func setDeckGain(_ deck: CrossfadeDeck, decibels: Float)
    /// 指定 deck 已播放秒数（未挂载 / 未运行 = 0）。
    func deckElapsedSeconds(_ deck: CrossfadeDeck, sampleRate: Double) -> Double
    /// 当前出声 deck 的采样时间（未挂载 / 未运行 = nil）。
    func activeDeckSampleTime() -> AVAudioFramePosition?
}

/// 定时器工厂（淡化监控 / 包络 tick / 后台曲终检查）。
@MainActor
protocol PlaybackTimerScheduling {
    func scheduleRepeating(interval: TimeInterval, fire: @escaping @Sendable @MainActor () -> Void) -> Timer
}

/// 真实时间源（淡化进度）。
@MainActor
protocol PlaybackClockProviding {
    var now: Date { get }
}

/// 生产定时器：系统 `Timer`（与原实现同一构造方式）。
@MainActor
struct SystemPlaybackTimers: PlaybackTimerScheduling {
    static let shared = SystemPlaybackTimers()

    func scheduleRepeating(interval: TimeInterval, fire: @escaping @Sendable @MainActor () -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            Task { @MainActor in fire() }
        }
    }
}

/// 生产时间源：`Date()`（与原实现逐字一致）。
@MainActor
struct SystemPlaybackClock: PlaybackClockProviding {
    static let shared = SystemPlaybackClock()
    var now: Date { Date() }
}

extension PlayerEngine {
    // MARK: - deck 访问

    /// 当前出声 deck。commit 后为 B；下次淡化时 A 作为入曲 deck。
    var crossfadeActivePlayerNode: AVAudioPlayerNode {
        crossfadeActiveDeck == .b ? deckBNode : playerNode
    }

    func crossfadePlayerNode(for deck: CrossfadeDeck) -> AVAudioPlayerNode {
        deck == .b ? deckBNode : playerNode
    }

    func crossfadeGainNode(for deck: CrossfadeDeck) -> AVAudioUnitEQ {
        deck == .b ? deckBGainNode : deckAGainNode
    }

    /// 只读阶段（状态机唯一来源）。
    var crossfadePhase: CrossfadePhase {
        crossfadeState.phase
    }

    // MARK: - 跨平台辅助

    /// 格式兼容判定（两端同一纯函数）：只把 AVAudioFormat 映射成取值结构。
    static func crossfadeCanSchedule(_ currentFile: AVAudioFile, with nextFile: AVAudioFile) -> Bool {
        GaplessFormatCompatibility.canSchedule(
            current: crossfadeFormatTraits(currentFile.processingFormat),
            next: crossfadeFormatTraits(nextFile.processingFormat)
        )
    }

    private static func crossfadeFormatTraits(_ format: AVAudioFormat) -> GaplessFormatCompatibility.Traits {
        GaplessFormatCompatibility.Traits(
            sampleRate: format.sampleRate,
            channelCount: format.channelCount,
            commonFormatRawValue: format.commonFormat.rawValue,
            isInterleaved: format.isInterleaved
        )
    }

    // MARK: - 资格

    /// 把队列/引擎/设置现状映射成批 1 的纯资格输入。
    private func crossfadeEligibilityInput(
        track: Track,
        file: AVAudioFile,
        currentFile: AVAudioFile,
        enabled: Bool
    ) -> CrossfadeEligibilityInput {
        let url = LibraryRoot.absoluteURL(forStoredPath: track.path)
        return CrossfadeEligibilityInput(
            enabled: enabled,
            hasNextTrack: true,
            nextTrackIsNative: !SFBAudioEngineManager.canHandle(url: url),
            formatCompatible: Self.crossfadeCanSchedule(currentFile, with: file),
            sampleRateMatches: abs(file.processingFormat.sampleRate - currentFile.processingFormat.sampleRate) < 0.1,
            channelCountMatches: file.processingFormat.channelCount == currentFile.processingFormat.channelCount,
            isSingleTrackLoop: isLoopingSong,
            sleepTimerStopsAtTrackEnd: sleepTimerEndOfTrackArmedObserver?() ?? false,
            engineAvailable: deckDependencies.isAudioEngineRunning && audioFile != nil && !usingSFBEngine
        )
    }

    // MARK: - 预载完成后武装

    /// 下一首已预载（nextAudioFile/nextTrack）时尝试武装自动交叉淡化。
    /// - Returns: true = 本次已由淡化/gapless 互斥逻辑接管（调用方不要排 gapless）。
    @discardableResult
    func armCrossfadeIfPossible() -> Bool {
        switch crossfadePhase {
        case .armed:
            startCrossfadeMonitorIfNeeded()
            return true
        case .preloading, .fading, .committed:
            return true
        case .idle:
            break
        }

        let settings = DeleteSettings.load()
        guard settings.crossfadeEnabled,
              !usingSFBEngine, decodedSource == nil, // B1b：解码路由不武装淡化
              isPlaying,
              deckDependencies.isAudioEngineRunning,
              let currentFile = audioFile else {
            return false
        }

        #if os(macOS)
            // macOS 无预载链：武装时就地解析并打开下一首。
            guard let candidate = macCrossfadeCandidate(settings: settings) else { return false }
        #else
            guard let next = nextTrack,
                  let nextIndex = nextTrackIndex,
                  let nextFile = nextAudioFile,
                  playbackQueue.indices.contains(nextIndex),
                  playbackQueue[nextIndex].stableId == next.stableId,
                  nextIndex != currentIndex else {
                return false
            }
            let remaining = max(0, duration - currentTimeForCurrentNativeFile())
            let plan = CrossfadePlan(
                configuredSeconds: CrossfadePolicy.clamp(settings.crossfadeSeconds),
                remainingSeconds: remaining
            )
            let candidate = (track: next, index: nextIndex, file: nextFile, plan: plan)
        #endif
        guard candidate.plan.actualFadeSeconds > 0 else { return false }

        let input = crossfadeEligibilityInput(
            track: candidate.track,
            file: candidate.file,
            currentFile: currentFile,
            enabled: true
        )
        let eligibility = DecodedCrossfadeGate.evaluate(isDecodedSource: decodedSource != nil, input: input)
        guard eligibility.isEligible else {
            AppLog.info(.general, "ℹ️ 交叉淡化资格不足（\(eligibility.reason?.rawValue ?? "unknown")），走原切换")
            return false
        }

        crossfadeState.handle(.play)
        crossfadeState.handle(.ready)
        crossfadePlan = candidate.plan
        crossfadePendingTrack = candidate.track
        crossfadePendingIndex = candidate.index
        crossfadePendingFile = candidate.file
        crossfadePendingStartSeconds = 0
        crossfadeOutgoingReplayGainDB = eqManager.replayGainOffset
        crossfadeIncomingReplayGainDB = ReplayGainManager.shared.gain(for: candidate.track)
        crossfadeDidCommit = false
        startCrossfadeMonitorIfNeeded()

        AppLog.info(.general, "⏳ 交叉淡化已武装：\(candidate.plan.actualFadeSeconds)s，下一首 \(candidate.track.title)")
        return true
    }

    /// 仅撤掉「尚未开淡」的武装；fading/committed 由各自调用方显式 cancel。
    func cancelArmedCrossfade() {
        guard crossfadePhase == .preloading || crossfadePhase == .armed else { return }
        stopCrossfadeMonitor()
        crossfadeState.handle(.cancel)
        clearCrossfadePending()
    }

    // MARK: - 触发监控

    func startCrossfadeMonitorIfNeeded() {
        guard crossfadeMonitorTimer == nil, crossfadePhase == .armed else { return }
        crossfadeMonitorTimer = timerDependencies.scheduleRepeating(interval: 0.2) { [weak self] in
            self?.checkCrossfadeTrigger()
        }
    }

    func stopCrossfadeMonitor() {
        crossfadeMonitorTimer?.invalidate()
        crossfadeMonitorTimer = nil
    }

    /// 前台 0.25s / 后台 0.5s 都会调用；后台精度就是 0.5s（已拍板先走定时器方案）。
    func checkCrossfadeTrigger() {
        // 后台 0.5s / 前台 0.25s 兜底也推进正在进行的淡化（tick timer 可能被系统节流）。
        if crossfadePhase == .fading || crossfadePhase == .committed {
            crossfadeTick()
            return
        }
        guard crossfadePhase == .armed,
              isPlaying,
              deckDependencies.isAudioEngineRunning,
              let plan = crossfadePlan,
              let pending = crossfadePendingTrack,
              let pendingFile = crossfadePendingFile else {
            return
        }
        var triggerPlan = plan
        #if os(macOS)
            // 武装发生在起播时：触发点按当前剩余重算，队列已变则撤掉武装。
            guard let refreshed = macRefreshCrossfadeTrigger(plan: plan, pending: pending) else {
                cancelArmedCrossfade()
                return
            }
            triggerPlan = refreshed
        #endif
        let remaining = duration - currentTimeForCurrentNativeFile()
        guard remaining <= plan.triggerThresholdSeconds else { return }
        _ = startCrossfade(
            track: pending,
            file: pendingFile,
            index: crossfadePendingIndex,
            plan: triggerPlan,
            startSeconds: crossfadePendingStartSeconds
        )
    }

    // MARK: - 开淡

    /// 在非出声 deck 上排好入曲并启动包络 tick。
    @discardableResult
    private func startCrossfade(
        track: Track,
        file: AVAudioFile,
        index: Int?,
        plan: CrossfadePlan,
        startSeconds: Double
    ) -> Bool {
        guard deckDependencies.isAudioEngineRunning else {
            AppLog.warn(.general, "⚠️ 交叉淡化取消：引擎未运行")
            cancelCrossfade(restoreGain: true)
            return false
        }
        guard crossfadePhase == .armed else { return false }

        let sampleRate = file.processingFormat.sampleRate
        let startFrame = AVAudioFramePosition((max(0, startSeconds) * sampleRate).rounded())
        guard startFrame >= 0, startFrame < file.length else {
            AppLog.warn(.general, "⚠️ 交叉淡化取消：入曲起点越界 frame=\(startFrame)")
            cancelCrossfade(restoreGain: true)
            return false
        }
        let remainingFrames = file.length - startFrame
        guard remainingFrames > 0, remainingFrames <= AVAudioFramePosition(AVAudioFrameCount.max) else {
            AppLog.warn(.general, "⚠️ 交叉淡化取消：入曲帧数越界 \(remainingFrames)")
            cancelCrossfade(restoreGain: true)
            return false
        }
        let frameCount = AVAudioFrameCount(remainingFrames)

        let outgoingDeck = crossfadeActiveDeck
        let incomingDeck: CrossfadeDeck = outgoingDeck == .a ? .b : .a
        let decks = deckDependencies
        decks.stopAndResetDeck(incomingDeck)
        decks.setDeckGain(incomingDeck, decibels: CrossfadeEnvelope.silenceDecibels)
        decks.setDeckGain(outgoingDeck, decibels: CrossfadeEnvelope.decibels(forGain: 1))

        let generation = scheduleGeneration.current
        decks.scheduleDeckSegment(
            incomingDeck,
            file: file,
            startingFrame: startFrame,
            frameCount: frameCount
        ) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.crossfadeIncomingSegmentFinished(
                    deck: incomingDeck,
                    generation: generation,
                    trackStableId: track.stableId,
                    trackIndex: index
                )
            }
        }

        crossfadeOutgoingDeck = outgoingDeck
        crossfadeIncomingDeck = incomingDeck
        crossfadeOutgoingReplayGainDB = eqManager.replayGainOffset
        crossfadeIncomingReplayGainDB = ReplayGainManager.shared.gain(for: track)
        crossfadePlan = plan
        crossfadePendingTrack = track
        crossfadePendingIndex = index
        crossfadePendingFile = file
        crossfadePendingStartSeconds = max(0, startSeconds)
        crossfadeDidCommit = false
        crossfadeFadeStartedAt = clockDependencies.now

        decks.playDeck(incomingDeck)
        if crossfadePhase == .armed {
            crossfadeState.handle(.trigger)
        }
        startCrossfadeTickTimer()
        AppLog.info(.general, "🎚️ 交叉淡化开始：\(plan.actualFadeSeconds)s deck=\(incomingDeck.rawValue)")
        return true
    }

    // MARK: - 包络 tick

    private func startCrossfadeTickTimer() {
        crossfadeTickTimer?.invalidate()
        crossfadeTickTimer = timerDependencies.scheduleRepeating(interval: 0.03) { [weak self] in
            self?.crossfadeTick()
        }
    }

    func crossfadeTick() {
        guard crossfadePhase == .fading || crossfadePhase == .committed,
              let startedAt = crossfadeFadeStartedAt,
              let plan = crossfadePlan else {
            return
        }
        let fadeSeconds = plan.actualFadeSeconds
        guard fadeSeconds > 0 else {
            finishCrossfade()
            return
        }
        let progress = min(1, max(0, clockDependencies.now.timeIntervalSince(startedAt) / fadeSeconds))
        applyCrossfadeGains(progress: progress)
        if !crossfadeDidCommit, progress >= CrossfadePlan.commitProgress {
            commitCrossfade()
        }
        if progress >= 1 {
            finishCrossfade()
        }
    }

    /// 增益 = 包络 dB + 各自 ReplayGain 相对共享 EQ 已下发值的补偿。
    private func applyCrossfadeGains(progress: Double) {
        let gains = CrossfadePolicy.envelope.gains(at: progress)
        let sharedRG = eqManager.replayGainOffset
        let outgoingDB = CrossfadeEnvelope.decibels(forGain: gains.outgoing)
            + Float(crossfadeOutgoingReplayGainDB - sharedRG)
        let incomingDB = CrossfadeEnvelope.decibels(forGain: gains.incoming)
            + Float(crossfadeIncomingReplayGainDB - sharedRG)
        deckDependencies.setDeckGain(crossfadeOutgoingDeck, decibels: outgoingDB)
        deckDependencies.setDeckGain(crossfadeIncomingDeck, decibels: incomingDB)
    }

    // MARK: - commit（50%）

    @discardableResult
    private func commitCrossfade() -> Bool {
        guard !crossfadeDidCommit,
              let next = crossfadePendingTrack,
              let nextIndex = crossfadePendingIndex,
              let nextFile = crossfadePendingFile else {
            return false
        }
        crossfadeDidCommit = true
        crossfadeState.handle(.commit)
        crossfadeActiveDeck = crossfadeIncomingDeck

        currentIndex = nextIndex
        duration = Double(nextFile.length) / nextFile.processingFormat.sampleRate
        seekTimeOffset = crossfadePendingStartSeconds
        nodeTimelineStartSampleTime = 0
        playbackTime = crossfadePendingStartSeconds
            + deckDependencies.deckElapsedSeconds(crossfadeIncomingDeck, sampleRate: nextFile.processingFormat.sampleRate)
        audioFile = nextFile
        currentTrack = next
        playbackState = .playing
        isPlaying = true

        #if os(iOS)
            transportDependencies.telemetry.recordPlaybackBegan(track: next, at: 0)
        #else
            PlayHistoryRecorder.shared.playbackBegan(track: next, at: 0)
        #endif
        nextAudioFile = nil
        nextTrack = nil
        nextTrackIndex = nil
        nextTimelineStartSampleTime = nil
        gaplessScheduled = false
        isPreloadingNext = false

        #if os(iOS)
            resetNowPlayingCachesForTrackChange()
            lastControlCenterUpdate = 0
            transportDependencies.telemetry.updateNowPlayingInfoEnhanced()
            transportDependencies.telemetry.updateWidgetData()
        #else
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
        #endif
        AppLog.info(.general, "🔀 交叉淡化 commit：切到 \(next.title)（activeDeck=\(crossfadeActiveDeck.rawValue)）")
        return true
    }

    private func elapsedOfPlayerNode(_ node: AVAudioPlayerNode, sampleRate: Double) -> Double {
        guard sampleRate > 0,
              audioEngine.attachedNodes.contains(node),
              audioEngine.isRunning,
              let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime) else {
            return 0
        }
        return max(0, Double(playerTime.sampleTime) / sampleRate)
    }

    // MARK: - 收尾

    private func finishCrossfade() {
        crossfadeTickTimer?.invalidate()
        crossfadeTickTimer = nil
        stopCrossfadeMonitor()
        if !crossfadeDidCommit, !commitCrossfade() {
            // 待切数据已失效：不要停掉当前出声 deck，只复位状态。
            crossfadeState.reset()
            clearCrossfadePending()
            return
        }
        deckDependencies.stopAndResetDeck(crossfadeOutgoingDeck)
        deckDependencies.setDeckGain(crossfadeOutgoingDeck, decibels: 0)
        deckDependencies.setDeckGain(crossfadeIncomingDeck, decibels: 0)
        crossfadeState.reset()
        clearCrossfadePending()
        AppLog.info(.general, "✅ 交叉淡化收尾（activeDeck=\(crossfadeActiveDeck.rawValue)）")
        #if os(iOS)
            preloadAndScheduleNextIfNeeded()
        #else
            armCrossfadeIfPossible()
        #endif
    }

    private func crossfadeIncomingSegmentFinished(
        deck: CrossfadeDeck,
        generation: UInt64,
        trackStableId: String?,
        trackIndex: Int?
    ) async {
        if crossfadePhase == .fading || crossfadePhase == .committed, deck == crossfadeIncomingDeck {
            // 入曲比淡化还短：强制收尾（commit 已在 50% 完成或在此补做）。
            finishCrossfade()
            return
        }
        #if os(iOS)
            await handleScheduledSegmentFinished(
                generation: generation,
                trackStableId: trackStableId,
                trackIndex: trackIndex,
                deck: deck
            )
        #else
            await handleMacSegmentFinished(generation: generation, trackStableId: trackStableId, deck: deck)
        #endif
    }

    // MARK: - cancel / pause / 生命周期

    /// 取消淡化。fading 停入曲；committed 停出曲（入曲已成当前曲，继续播）。
    func cancelCrossfade(restoreGain: Bool) {
        let phase = crossfadePhase
        guard phase != .idle else {
            stopCrossfadeMonitor()
            return
        }
        crossfadeTickTimer?.invalidate()
        crossfadeTickTimer = nil
        stopCrossfadeMonitor()
        switch phase {
        case .fading:
            deckDependencies.stopAndResetDeck(crossfadeIncomingDeck)
        case .committed:
            deckDependencies.stopAndResetDeck(crossfadeOutgoingDeck)
        case .preloading, .armed, .idle:
            break
        }
        if restoreGain {
            deckDependencies.setDeckGain(.a, decibels: 0)
            deckDependencies.setDeckGain(.b, decibels: 0)
        }
        crossfadeState.reset()
        clearCrossfadePending()
        AppLog.info(.general, "⏹ 交叉淡化取消（phase=\(phase.rawValue)）")
    }

    /// 暂停钩子：fading 回 armed 并恢复 A 增益；committed 直接收尾出曲 deck。
    func handlePauseDuringCrossfade() {
        switch crossfadePhase {
        case .preloading, .armed:
            stopCrossfadeMonitor()
            crossfadeState.handle(.cancel)
            clearCrossfadePending()
        case .fading:
            crossfadeTickTimer?.invalidate()
            crossfadeTickTimer = nil
            stopCrossfadeMonitor()
            deckDependencies.stopAndResetDeck(crossfadeIncomingDeck)
            deckDependencies.setDeckGain(crossfadeIncomingDeck, decibels: 0)
            deckDependencies.setDeckGain(crossfadeOutgoingDeck, decibels: 0)
            crossfadeState.handle(.pause)
            crossfadeDidCommit = false
            crossfadeFadeStartedAt = nil
        case .committed:
            crossfadeTickTimer?.invalidate()
            crossfadeTickTimer = nil
            stopCrossfadeMonitor()
            deckDependencies.stopAndResetDeck(crossfadeOutgoingDeck)
            deckDependencies.setDeckGain(crossfadeOutgoingDeck, decibels: 0)
            deckDependencies.setDeckGain(crossfadeIncomingDeck, decibels: 0)
            crossfadeState.reset()
            clearCrossfadePending()
        case .idle:
            break
        }
    }

    /// 停掉两个 deck 并复位状态（换曲/停止/重排前的统一入口）。
    func stopAllCrossfadeDecks() {
        cancelCrossfade(restoreGain: false)
        deckDependencies.stopAndResetDeck(.a)
        deckDependencies.stopAndResetDeck(.b)
        deckDependencies.setDeckGain(.a, decibels: 0)
        deckDependencies.setDeckGain(.b, decibels: 0)
        crossfadeActiveDeck = .a
    }

    private func clearCrossfadePending() {
        crossfadePlan = nil
        crossfadePendingTrack = nil
        crossfadePendingIndex = nil
        crossfadePendingFile = nil
        crossfadePendingStartSeconds = 0
        crossfadeFadeStartedAt = nil
        crossfadeDidCommit = false
    }

    /// 手动 next/prev：固定 0.4s 淡化；任何条件不满足都返回 false 让调用方回退原路径。
    func attemptManualCrossfade(targetIndex: Int) async -> Bool {
        guard DeleteSettings.load().crossfadeEnabled,
              isPlaying,
              !usingSFBEngine,
              deckDependencies.isAudioEngineRunning,
              let currentFile = audioFile,
              playbackQueue.indices.contains(targetIndex),
              targetIndex != currentIndex else {
            return false
        }
        if crossfadePhase != .idle {
            cancelCrossfade(restoreGain: true)
        }

        let target = playbackQueue[targetIndex]
        let remaining = max(0, duration - currentTimeForCurrentNativeFile())
        let plan = CrossfadePolicy.manualFade(remainingSeconds: remaining)
        guard plan.actualFadeSeconds > 0 else { return false }

        let url = LibraryRoot.absoluteURL(forStoredPath: target.path)
        guard !SFBAudioEngineManager.canHandle(url: url) else { return false }

        let file: AVAudioFile
        if nextTrack?.stableId == target.stableId, nextTrackIndex == targetIndex, let preloaded = nextAudioFile {
            file = preloaded
        } else {
            do {
                #if os(iOS)
                    file = try await openNativeAudioFile(at: url)
                #else
                    file = try AVAudioFile(forReading: url)
                #endif
            } catch {
                AppLog.info(.general, "ℹ️ 手动淡化回退：无法打开 \(target.title)（\(error.localizedDescription)）")
                return false
            }
        }

        let input = crossfadeEligibilityInput(
            track: target,
            file: file,
            currentFile: currentFile,
            enabled: true
        )
        let eligibility = CrossfadeEligibility.evaluate(input)
        guard eligibility.isEligible else {
            AppLog.info(.general, "ℹ️ 手动淡化资格不足（\(eligibility.reason?.rawValue ?? "unknown")），走原切歌")
            return false
        }

        let startSeconds = await crossfadeStartSeconds(for: target, url: url)
        // 先走状态机进入 armed，再开淡（手动路径不受自动触发阈值影响）。
        crossfadeState.handle(.play)
        crossfadeState.handle(.ready)
        return startCrossfade(
            track: target,
            file: file,
            index: targetIndex,
            plan: plan,
            startSeconds: startSeconds
        )
    }

    /// 跳过开头静音：有缓存 profile 用纯函数算起点，否则 0 并记日志。
    private func crossfadeStartSeconds(for track: Track, url: URL) async -> Double {
        guard DeleteSettings.load().skipSilenceEnabled else { return 0 }
        guard let ranges = await SilenceProfileScanner.shared.cachedProfile(for: url, trackId: track.stableId) else {
            AppLog.info(.general, "ℹ️ 交叉淡化入曲无静音 profile，从 0 开始：\(track.title)")
            return 0
        }
        return SilenceSkipPolicy.adjustedStartPosition(start: 0, ranges: ranges)
    }
}

// MARK: - 注入出口解析（Q7-2 B2）

extension PlayerEngine {
    /// 交叉淡化 / 排段实际使用的 deck 出口：注入优先，否则引擎自身。
    var deckDependencies: any PlaybackDeckControlling { crossfadeDeckSeam ?? self }

    /// 定时器工厂：注入优先，否则系统定时器（构造方式与注入前一致）。
    var timerDependencies: any PlaybackTimerScheduling { playbackTimerSeam ?? SystemPlaybackTimers.shared }

    /// 时间源：注入优先，否则 `Date()`。
    var clockDependencies: any PlaybackClockProviding { playbackClockSeam ?? SystemPlaybackClock.shared }
}

// MARK: - 生产依赖实现（Q7-2 B2）

// 注入前这些 deck 操作本来就写在淡化/排段代码里；这里只做协议转调，
// 生产路径的节点/增益/时间读取与注入前逐字一致。
extension PlayerEngine: PlaybackDeckControlling {
    var isAudioEngineRunning: Bool { audioEngine.isRunning }

    var isActiveDeckPlaying: Bool { crossfadeActivePlayerNode.isPlaying }

    func stopAndResetDeck(_ deck: CrossfadeDeck) {
        let node = crossfadePlayerNode(for: deck)
        node.stop()
        node.reset()
    }

    func playDeck(_ deck: CrossfadeDeck) {
        crossfadePlayerNode(for: deck).play()
    }

    func scheduleDeckSegment(
        _ deck: CrossfadeDeck,
        file: AVAudioFile,
        startingFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        completion: @escaping @Sendable () -> Void
    ) {
        crossfadePlayerNode(for: deck).scheduleSegment(
            file,
            startingFrame: startingFrame,
            frameCount: frameCount,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { _ in completion() }
    }

    func setDeckGain(_ deck: CrossfadeDeck, decibels: Float) {
        crossfadeGainNode(for: deck).globalGain = decibels
    }

    func deckElapsedSeconds(_ deck: CrossfadeDeck, sampleRate: Double) -> Double {
        elapsedOfPlayerNode(crossfadePlayerNode(for: deck), sampleRate: sampleRate)
    }

    func activeDeckSampleTime() -> AVAudioFramePosition? {
        currentNodeSampleTime()
    }
}
