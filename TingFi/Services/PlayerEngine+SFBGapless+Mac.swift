//
//  PlayerEngine+SFBGapless+Mac.swift
//  TingFi
//
//  macOS SFB 路径的无缝（gapless）预排：把下一首解码器排进 SFBAudioPlayer 队列，
//  曲终由引擎接续，避免 player.stop() + 重建解码器带来的固定间隙。
//
//  判定：曲目选择复用 GaplessNextIndex（与 iOS 预调度同一语义）；预排候选、看门狗宽限、
//  接续后的状态推进已抽到跨平台 SFBGaplessPlans.swift（2026-12-07 B6b），本文件只剩编排。
//  格式兼容性交给引擎自身 formatWillBeGaplessIfEnqueued（声道数 / 采样率 / 声道布局等价）。
//  不兼容时不排、保留普通切歌间隙并落日志 —— 不做伪 gapless。
//
//  2026-12-01 A3：从 PlayerEngine+AudioScheduling.swift（macOS 分支）拆出，
//  保证单文件不超结构预算（600 行）。
//

#if os(macOS)
    import Foundation

    extension PlayerEngine {
        // MARK: - SFB 无缝预排（macOS）

        /// 把队列里的下一首预排进 SFBAudioPlayer（同格式才排；不兼容则保留普通切歌）。
        ///
        /// 候选判定见 `SFBGaplessPreloadDecision`（与 iOS 预调度同一套队列语义）；
        /// 格式判定交给引擎（`formatWillBeGaplessIfEnqueued`）——不在这里复制第二套格式语义。
        func preloadSFBGaplessNextIfNeeded() {
            // CUE 虚拟曲目：切曲要重新开文件并 seek 到窗口起点，SFB 预排会从文件 0 帧播。
            guard currentCueWindow == nil else { return }
            guard let nextIndex = SFBGaplessPreloadDecision.candidateIndex(
                usingSFBEngine: usingSFBEngine,
                isPlaying: isPlaying,
                isLoadingTrack: isLoadingTrack,
                queueCount: playbackQueue.count,
                currentIndex: currentIndex,
                isRepeating: isRepeating,
                isLoopingSong: isLoopingSong,
                pendingStableId: sfbPendingGaplessNext?.stableId,
                stableIdAt: { playbackQueue[$0].stableId }
            ) else { return }

            let candidate = playbackQueue[nextIndex]
            guard candidate.cueSourcePath == nil else { return }
            // 辅助路径唯一入口：WebDAV 行缓存未命中 → 跳过 gapless 预排（不把 remotePath 当本地路径）。
            guard let url = WebDAVTrackLocator.auxiliaryLocalURL(for: candidate) else { return }
            sfbPendingGaplessNext = candidate
            sfbAudioManager.onGaplessNextStarted = { [weak self] in
                self?.handleSFBGaplessNextStarted()
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                let queued = await self.sfbAudioManager.prepareGaplessNext(url: url)
                // 预排没成功（格式不一致 / 解码失败）：清掉待接续标记，曲终走普通切歌（允许间隙）。
                if !queued, self.sfbPendingGaplessNext?.stableId == candidate.stableId {
                    self.sfbPendingGaplessNext = nil
                }
            }
        }

        /// 引擎已无缝切到预排的下一首：推进 index / currentTrack / 进度，不重启引擎。
        private func handleSFBGaplessNextStarted() {
            guard usingSFBEngine, let pending = sfbPendingGaplessNext else { return }
            guard let nextIndex = GaplessNextIndex.next(
                      queueCount: playbackQueue.count,
                      currentIndex: currentIndex,
                      isRepeating: isRepeating,
                      isLoopingSong: isLoopingSong
                  ), playbackQueue.indices.contains(nextIndex),
                  playbackQueue[nextIndex].stableId == pending.stableId else {
                // 队列在预排后变过（正常路径已被 clearQueuedGaplessNext 作废）：停手，交给曲终兜底。
                sfbPendingGaplessNext = nil
                return
            }

            // Play history: settle the finished track before switching.
            PlayHistoryRecorder.shared.playbackEnded(track: currentTrack, at: duration)
            applySFBGaplessAdvance(SFBGaplessAdvance(
                index: nextIndex,
                track: pending,
                duration: sfbAudioManager.duration
            ))
            // Play history: the gapless next track starts a new session.
            PlayHistoryRecorder.shared.playbackBegan(track: pending, at: 0)

            sfbPendingGaplessNext = nil
            sfbGaplessWatchdogDeadline = nil
            // macOS 的 updateNowPlayingInfoEnhanced() 每次重建 info 字典，无需 iOS 的缓存复位。
            updateNowPlayingInfoEnhanced()
            updateWidgetData()
            // 链式预排：继续保持「下一首已就绪」。
            preloadSFBGaplessNextIfNeeded()
        }

        /// 预排后曲终未按时接续的兜底：宽限 2s，再不接续就作废预排并走普通切歌。
        func handleSFBGaplessStallIfNeeded() {
            switch SFBGaplessStallDecision.make(deadline: sfbGaplessWatchdogDeadline, now: Date()) {
            case let .startWindow(deadline):
                sfbGaplessWatchdogDeadline = deadline
                return
            case .wait:
                return
            case .fallback:
                AppLog.warn(.general, "⚠️ Gapless 接续超时（delegate 未到），回退普通切歌")
            }

            sfbAudioManager.clearQueuedGaplessNext()
            sfbPendingGaplessNext = nil
            sfbGaplessWatchdogDeadline = nil
            Task { @MainActor [weak self] in
                await self?.handleTrackEnd()
            }
        }
    }
#endif
