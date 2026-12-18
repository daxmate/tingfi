//
//  PlayerEngine+MacPlaybackHealth.swift
//  TingFi
//  TingFiMac target only.
//
//  macOS「假播放」的诊断与兜底（2026-12-09 真机 P0）。
//
//  症状：按钮已是暂停态、进度条恒为 0、没有声音；日志只有
//  `✅ macOS playback started`，之后既无 segment finished 也无错误 ——
//  说明 isPlaying 与「节点真的在渲染」脱钩了。
//
//  两条兜底（只按可观测事实判定，不猜行为）：
//   ① AVAudioEngineConfigurationChange：macOS 没有 iOS 那套音频会话通知链，
//      硬件采样率切换（采样率匹配功能）/ 输出设备变化会让引擎自己停掉而无人处理
//      → 停在 isPlaying=true、没有渲染 = 假播放。这里补上 macOS 的重配自愈。
//   ② 起播推进校验：起播后先采基线、再复查 sampleTime 是否推进；未推进先重建一次，
//      仍不推进 → 回退停止态 + 用户可见提示（绝不留在「显示在播但无声」）。
//
//  纯判定在 MacPlaybackGate（两端都编、单测锁定），本文件只做采集与执行。
//

#if os(macOS)
    import AVFoundation
    import Foundation

    extension PlayerEngine {
        /// 重配通知只装一次（PlayerEngine 是单例；extension 不能加存储属性实例，
        /// 但 static 存储属性可以）。
        private static var macEngineConfigurationObserverInstalled = false

        // MARK: - 探针

        /// 当前出声 deck 的可观测状态（假播放排查的唯一采集点）。
        func macPlaybackProbe() -> MacPlaybackGate.PlaybackProbe {
            let node = crossfadeActivePlayerNode
            return MacPlaybackGate.PlaybackProbe(
                engineRunning: audioEngine.isRunning,
                nodeAttached: audioEngine.attachedNodes.contains(node),
                nodePlaying: node.isPlaying,
                hasRenderTime: node.lastRenderTime != nil,
                sampleTime: currentNodeSampleTime()
            )
        }

        /// 起播校验的两段等待（只影响校验时刻，不影响起播手感）。
        static let macStartVerifyBaselineDelayNanos: UInt64 = 350_000_000
        static let macStartVerifyConfirmDelayNanos: UInt64 = 700_000_000
        /// 引擎重配通知的合并窗口（硬件可能连发多条）。
        static let macEngineRecoveryCoalesceNanos: UInt64 = 120_000_000

        // MARK: - 起播推进校验

        /// 起播后登记一次「是否真的在推进」校验（play() 成功路径的终点）。
        /// - Parameter recoveryAttempted: 本次起播本身是否就是自愈重建（是 → 再卡住就回退停止态）。
        func armMacStartVerification(recoveryAttempted: Bool) {
            macStartVerificationTask?.cancel()
            let generation = scheduleGeneration.current
            let trackId = currentTrack?.stableId
            macStartVerificationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(nanoseconds: Self.macStartVerifyBaselineDelayNanos)
                guard !Task.isCancelled,
                      self.macVerificationStillValid(generation: generation, trackId: trackId) else { return }
                let baseline = self.macPlaybackProbe()
                AppLog.info(.general, "🔎 macOS 起播校验 baseline: \(baseline.logText)")
                try? await Task.sleep(nanoseconds: Self.macStartVerifyConfirmDelayNanos)
                guard !Task.isCancelled,
                      self.macVerificationStillValid(generation: generation, trackId: trackId) else { return }
                let later = self.macPlaybackProbe()
                let verdict = MacPlaybackGate.progressVerdict(baseline: baseline, later: later)
                switch MacPlaybackGate.startVerificationAction(verdict: verdict, recoveryAttempted: recoveryAttempted) {
                case .keepPlaying:
                    AppLog.info(.general, "✅ macOS 起播校验通过（node 在推进）")
                case .rebuild:
                    let blocker = MacPlaybackGate.sampleTimeBlocker(later) ?? "sample-not-advancing"
                    AppLog.warn(.general, "⚠️ macOS 起播校验未推进（\(blocker)）→ 重建调度: \(later.logText)")
                    await self.recoverMacPlayback(reason: "start-verification")
                case .failToStopped:
                    self.failMacPlaybackToStopped()
                }
            }
        }

        /// 校验期间现场是否仍然成立（换歌 / 暂停 / 再次 seek 都会让旧校验作废）。
        private func macVerificationStillValid(generation: UInt64, trackId: String?) -> Bool {
            isPlaying && !usingSFBEngine && !isLoadingTrack && playbackState == .playing
                && scheduleGeneration.isCurrent(generation)
                && currentTrack?.stableId == trackId
        }

        // MARK: - 自愈 / 兜底终态

        /// 重建一次调度（引擎被硬件重配停掉 / 起播没推进）：按当前对外位置重走 play()。
        /// 与 iOS 的 engine-configuration 恢复同一口径：置暂停 → play() 重新排段。
        func recoverMacPlayback(reason: String) async {
            guard isPlaying, !usingSFBEngine, !isLoadingTrack, audioFile != nil else { return }
            let probe = macPlaybackProbe()
            AppLog.warn(.general, "♻️ macOS 播放自愈（\(reason)）：pos=\(String(format: "%.2f", playbackTime))s \(probe.logText)")
            macPlaybackRecoveryAttempted = true
            isPlaying = false
            playbackState = .paused
            stopPlaybackTimer()
            cancelPendingCompletions()
            stopAllCrossfadeDecks()
            play()
        }

        /// 兜底终态：绝不留在「显示在播但无声」——回停止态 + 用户可见提示。
        func failMacPlaybackToStopped() {
            let probe = macPlaybackProbe()
            AppLog.error(.general, "❌ macOS 假播放兜底：两次未推进，回退停止态 \(probe.logText)")
            macStartVerificationTask = nil
            macPlaybackRecoveryAttempted = false
            cancelPendingCompletions()
            stopAllCrossfadeDecks()
            stopPlaybackTimer()
            isPlaying = false
            playbackState = .stopped
            seekTimeOffset = 0
            playbackTime = 0
            nodeTimelineStartSampleTime = 0
            lastKnownPlaybackPosition = 0
            lastKnownPlaybackPositionUpdatedAt = Date()
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
            let pathExtension = currentTrack.map { LibraryRoot.absoluteURL(forStoredPath: $0.path).pathExtension } ?? ""
            reportPlaybackFailure(PlaybackFailureMessage.messageKey(pathExtension: pathExtension).localized)
        }

        // MARK: - 引擎重配（macOS 版）

        /// 只装一次：AVAudioEngine 在硬件重配（采样率切换 / 输出设备变化）时会自己停掉。
        /// macOS 没有 iOS 的 AVAudioSession 通知链，缺这条就没有任何恢复入口。
        func ensureMacEngineConfigurationObserver() {
            guard !Self.macEngineConfigurationObserverInstalled else { return }
            Self.macEngineConfigurationObserverInstalled = true
            let token = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: nil,
                queue: nil
            ) { @Sendable [weak self] notification in
                guard let changedEngine = notification.object as? AVAudioEngine else { return }
                let engineID = ObjectIdentifier(changedEngine)
                Task { @MainActor [weak self] in
                    self?.handleMacEngineConfigurationChange(engineID)
                }
            }
            notificationObservers.append(token)
        }

        private func handleMacEngineConfigurationChange(_ engineID: ObjectIdentifier) {
            guard engineID == ObjectIdentifier(audioEngine), !usingSFBEngine else { return }
            AppLog.warn(.general, "🔄 macOS 引擎重配通知：isPlaying=\(isPlaying) engineRunning=\(audioEngine.isRunning) node=\(crossfadeActivePlayerNode.isPlaying)")
            // 引擎仍在跑 = 我们自己的 connect / prepare 余波，交给起播校验判定，不在这里抢跑。
            guard isPlaying, !isLoadingTrack, audioFile != nil, !audioEngine.isRunning else { return }
            guard engineConfigurationRecoveryTask == nil else { return }
            engineConfigurationRecoveryTask = Task { @MainActor [weak self] in
                defer { self?.engineConfigurationRecoveryTask = nil }
                try? await Task.sleep(nanoseconds: Self.macEngineRecoveryCoalesceNanos)
                guard let self, self.isPlaying, !self.isLoadingTrack, !self.usingSFBEngine else { return }
                await self.recoverMacPlayback(reason: "engine-configuration-change")
            }
        }

        // MARK: - 段完成回调（自 +AudioScheduling 的 macOS 分支搬来，补原因日志）

        func handleMacSegmentFinished(generation: UInt64, trackStableId: String?, deck: CrossfadeDeck) async {
            let decision = MacPlaybackGate.segmentFinishDecision(
                crossfadeIdle: crossfadePhase == .idle,
                deckIsActive: deck == crossfadeActiveDeck,
                generationMatches: scheduleGeneration.isCurrent(generation),
                isPlaying: isPlaying,
                completionTrackId: trackStableId,
                currentTrackId: currentTrack?.stableId
            )
            guard decision == .handle else {
                // 每一处早退都必须能区分原因：被门禁吞掉的 callback 与「压根没排上段」
                // 在日志上必须可分辨，否则「假播放」永远只能靠猜（2026-12-09）。
                AppLog.info(
                    .general,
                    "⏭️ macOS segment finished 被拦下：\(decision.logText) gen=\(generation)/\(scheduleGeneration.current) deck=\(deck.rawValue)/\(crossfadeActiveDeck.rawValue)"
                )
                return
            }
            // cue 段完成可能提前到达：必须到窗口终点才算曲终。
            if currentTrack?.cueSourcePath != nil,
               !MacPlaybackGate.cueSegmentReachedEnd(playbackTime: playbackTime, duration: duration) {
                AppLog.info(.general, "⏹️ segment finished 早于窗口终点，忽略: \(currentTrack?.title ?? "-") \(String(format: "%.1f", playbackTime))/\(String(format: "%.1f", duration))")
                return
            }
            AppLog.info(.general, "⏹️ segment finished → 曲终: \(currentTrack?.title ?? "-")")
            await handleTrackEnd()
        }
    }

    extension MacPlaybackGate.PlaybackProbe {
        /// 一行可复制进报告的现场（每项值 + nil 原因都在这）。
        var logText: String {
            let sample = sampleTime.map(String.init) ?? "nil"
            let blocker = MacPlaybackGate.sampleTimeBlocker(self) ?? "none"
            return "engine=\(engineRunning) attached=\(nodeAttached) node=\(nodePlaying) render=\(hasRenderTime) sample=\(sample) blocker=\(blocker)"
        }
    }

    extension MacPlaybackGate.SegmentFinishDecision {
        var logText: String {
            switch self {
            case .handle: return "handle"
            case .crossfadeBusy: return "crossfadeBusy"
            case .inactiveDeck: return "inactiveDeck"
            case .staleGeneration: return "staleGeneration"
            case .notPlaying: return "notPlaying"
            case .trackChanged: return "trackChanged"
            }
        }
    }
#endif
