//  PlayerEngine+PlaybackControl.swift
//  TingFi
//
//  Playback control for PlayerEngine (iOS): playback rate, the loadTrack
//  chain (native file open, preloaded next-track buffer) and the cleanup of
//  the current playback that a new load replaces.
//
//  2026-09-19 结构拆分（纯搬家，无逻辑变更）。同族文件：
//    · PlayerEngine+PlaybackControl+Transport.swift — play/pause/stop/cancel
//    · PlayerEngine+PlaybackControl+Seek.swift      — seek
//    · PlayerEngine+PlaybackControl+Mac.swift       — macOS 原生播放链
#if os(iOS)
    import AVFoundation
    import Foundation

    /// 播放清理出口的注入缝（S3，仅 iOS）。
    ///
    /// `cleanupCurrentPlayback` 的「停表 / 清解码源 / 停 SFB」三个出口收成协议，
    /// 其余清理出口（`cancelPendingCompletions` / `stopAllCrossfadeDecks`）复用 S2 的
    /// `PlaybackQueueServing`。生产 conformance = 引擎自身（`teardownSeam` 为 nil 时
    /// `(teardownSeam ?? self)` 直达原方法），零胶水、零行为变化。
    @MainActor
    protocol PlaybackTeardownServing: AnyObject {
        func stopPlaybackTimer()
        func clearDecodedPlayback()
        func stopSFBAudio()
    }

    extension PlayerEngine: PlaybackTeardownServing {
        /// 生产实现：原样转调 SFB 管理器（cleanup 之外的调用方不变）。
        func stopSFBAudio() { sfbAudioManager.stop() }
    }

    /// 载入链「曲目来源」出口的注入缝（S4，仅 iOS）。
    ///
    /// `performLoadTrack` 的 bookmark 解析、security-scoped 资源、文件存在性 / 文件保护、
    /// native 直开与解码源准备都落在这条协议上。生产 conformance = 引擎自身
    /// （`loadSourceSeam` 为 nil 时 `(loadSourceSeam ?? self)` 直达原方法 / 单例），零行为变化。
    @MainActor
    protocol PlaybackTrackSourceServing: AnyObject {
        func resolveBookmarkForTrack(_ track: Track) async -> URL?
        func startAccessingSecurityScopedResource(_ url: URL) -> Bool
        func stopAccessingSecurityScopedResource(_ url: URL)
        func fileExists(atPath path: String) -> Bool
        /// 去掉文件保护（原 `try? setAttributes([.protectionKey: .none])` 段，失败静默）。
        func removeFileProtection(at url: URL)
        /// S3 起 internal 的原生直读实现即 witness（qos 保留原签名）。
        func openNativeAudioFile(at url: URL, qos: DispatchQoS.QoSClass) async throws -> AVAudioFile
        /// 解码路由的「只准备、不落地」出口（原样返回 source / format / duration）。
        func prepareDecodedSource(
            at url: URL,
            track: Track,
            wasUsingSFBEngine: Bool
        ) async throws -> (source: DecodedTrackSource, format: AVAudioFormat, duration: TimeInterval)
    }

    extension PlayerEngine: PlaybackTrackSourceServing {
        func resolveBookmarkForTrack(_ track: Track) async -> URL? {
            await LibraryIndexer.shared.resolveBookmarkForTrack(track)
        }

        func startAccessingSecurityScopedResource(_ url: URL) -> Bool {
            url.startAccessingSecurityScopedResource()
        }

        func stopAccessingSecurityScopedResource(_ url: URL) {
            url.stopAccessingSecurityScopedResource()
        }

        func fileExists(atPath path: String) -> Bool {
            FileManager.default.fileExists(atPath: path)
        }

        func removeFileProtection(at url: URL) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.none],
                                                   ofItemAtPath: url.path)
        }
        // openNativeAudioFile / prepareDecodedSource：既有 internal 实现即 witness，无需胶水。
    }

    /// 载入链「引擎交接」出口的注入缝（S4，仅 iOS）。
    ///
    /// SFB 起停与读回、SFB→native 的会话 / 引擎复位、native 会话按格式配置。
    /// 生产 conformance = 引擎自身（`engineHandoffSeam` 为 nil 时落回原方法 / 管理器）。
    @MainActor
    protocol PlaybackEngineHandoffServing: AnyObject {
        func sfbLoadAndPlay(url: URL) async throws
        func sfbStop()
        func sfbSeek(to time: TimeInterval) throws
        var sfbDuration: TimeInterval { get }
        var sfbIsPlaying: Bool { get }
        func configureAudioSession(for format: AVAudioFormat) async
        func resetAudioSessionForNative() async
        func resetAudioEngineForNative()
    }

    extension PlayerEngine: PlaybackEngineHandoffServing {
        func sfbLoadAndPlay(url: URL) async throws {
            try await sfbAudioManager.loadAndPlay(url: url)
        }

        func sfbStop() { sfbAudioManager.stop() }

        func sfbSeek(to time: TimeInterval) throws {
            try sfbAudioManager.seek(to: time)
        }

        var sfbDuration: TimeInterval { sfbAudioManager.duration }
        var sfbIsPlaying: Bool { sfbAudioManager.isPlaying }
        // configureAudioSession / resetAudioSessionForNative / resetAudioEngineForNative：
        // 既有 internal 实现即 witness，无需胶水。
    }

    /// 载入链「收尾 / 装配」出口的注入缝（S4，仅 iOS）。
    ///
    /// 换曲时的淡化收尾、封面门控、跳静音起播、跟唱复位。生产 conformance = 引擎自身
    /// （`loadFinishingSeam` 为 nil 时落回原方法 / KaraokeController）。
    @MainActor
    protocol PlaybackLoadFinishingServing: AnyObject {
        func cancelCrossfade(restoreGain: Bool)
        func awaitFirstArtworkForCurrentTrack() async
        func applySkipSilenceStartIfNeeded(track: Track, url: URL) async
        func karaokeResetForNewTrack()
    }

    extension PlayerEngine: PlaybackLoadFinishingServing {
        /// 生产实现：原样转调跟唱控制器（performLoadTrack 之外的调用方不变）。
        func karaokeResetForNewTrack() { KaraokeController.shared.resetForNewTrack() }
        // cancelCrossfade / awaitFirstArtworkForCurrentTrack / applySkipSilenceStartIfNeeded：
        // 既有 internal 实现即 witness，无需胶水。
    }

    private extension PlayerEngine {
        /// 历史结算出口：注入的 telemetry 若实现 `PlaybackPauseStopPublishing` 就用它，
        /// 否则落回引擎自身（与 pause / stop 的 `pauseStopTelemetry` 同判据；那个是别的
        /// 文件私有，这里按同一口径单独留一份）。生产 = 引擎自身 → PlayHistoryRecorder.shared。
        var loadHistorySink: any PlaybackPauseStopPublishing {
            (transportDependencies.telemetry as? any PlaybackPauseStopPublishing) ?? self
        }
    }

    extension PlayerEngine {
        func setPlaybackRate(_ rate: Double) {
            // 决策上收纯函数（PlaybackQueuePlans.PlaybackRatePlan，有单测）：这里只落状态。
            let plan = PlaybackRatePlan(rate: rate, usingSFBEngine: usingSFBEngine)
            currentPlaybackRate = rate
            // rate == 1.0 时 bypass timePitch：AVAudioUnitTimePitch 从非 1.0 切回 1.0 时
            // phase-vocoder 窗口状态残留，rate=1.0 仍走 DSP → 持续失真
            // （2026-08-31 用户实测 0.7→1.0 声音失真）。1.0 本就不需要变速处理，
            // bypass 直通最干净；非 1.0 时恢复 DSP。
            timePitchNode.auAudioUnit.shouldBypassEffect = plan.bypassTimePitch
            // engine 未 setup 时设属性也安全：attach 后生效
            timePitchNode.rate = Float(rate)
            if plan.resetKaraokeForSFB {
                // SFB 引擎不支持变速：UI 立即复位显示（否则显示倍速档但实际没变速，
                // 2026-08-29 审计 #7）。currentPlaybackRate 保留用户值：切回 native 曲目时恢复。
                AppLog.warn(.general, "⚠️ SFBAudioEngine 暂不支持倍速（Opus/DSD 不变速）——复位跟唱倍速显示")
                KaraokeController.shared.resetSpeedForUnsupportedEngine()
            }
        }

        @discardableResult
        func loadTrack(_ track: Track, preservePlaybackTime: Bool = false) async -> Bool {
            // A song chosen on the phone or CarPlay supersedes any delayed route
            // recovery. Otherwise the 150 ms recovery for the old route can wake
            // after the new selection and reschedule the wrong playback state.
            cancelEngineConfigurationRecovery()
            let generation = loadGeneration.begin()

            currentLoadTask?.cancel()
            let task = Task { @MainActor [weak self] in
                guard let self else { return false }
                return await self.performLoadTrack(track, preservePlaybackTime: preservePlaybackTime, generation: generation)
            }
            currentLoadTask = task

            let loaded = await task.value
            if loadGeneration.isCurrent(generation) {
                currentLoadTask = nil
            }
            return loaded
        }

        private func isCurrentLoad(_ generation: UInt64) -> Bool {
            loadGeneration.canCommit(generation)
        }

        private func performLoadTrack(_ inputTrack: Track, preservePlaybackTime: Bool, generation: UInt64) async -> Bool {
            // 网络曲库已入库曲目（WebDAV / SMB）：确保本地缓存命中（缺失则下载）→ track.path 换成本地缓存 → 复用本地路由。
            var track = inputTrack
            if track.isNetworkLibrary {
                let resolved = await WebDAVTrackLocator.resolveForPlayer(track)
                if resolved.cancelled { return false }
                if let failureKey = resolved.failureKey {
                    if isCurrentLoad(generation) {
                        playbackState = .stopped
                        isLoadingTrack = false
                        reportPlaybackFailure(WebDAVStrings.message(for: failureKey))
                    }
                    return false
                }
                guard isCurrentLoad(generation) else { return false }
                track = resolved.track
            }

            // Determine actual format from file extension
            // 路径解析唯一入口：track.path 存存储形态（相对 Music 根），此处解回绝对 URL。
            let url = LibraryRoot.absoluteURL(forStoredPath: track.path)
            let formatInfo = PlaybackRouter.getFormatInfo(for: url)
            AppLog.info(.general, "📀 loadTrack called for: \(track.title) (format: \(formatInfo.format))")

            isLoadingTrack = true
            // 新一轮载入开始：清掉上一个失败提示（2026-09-12 审计 P8）
            clearPlaybackFailure()
            AppLog.info(.general, "🔄 Starting load process for: \(track.title)")

            // 切歌：清 AB 行号（保留跟唱模式/速度/单句循环）
            (loadFinishingSeam ?? self).karaokeResetForNewTrack()

            // 换曲前先收掉交叉淡化（出曲尾音不再保留）。
            (loadFinishingSeam ?? self).cancelCrossfade(restoreGain: false)
            // Play history: settle the outgoing session before the engine is torn
            // down, while the live position is still readable.
            // 出口走既有注入（Q7/PauseStop），位置取注入的 telemetry（生产 = 引擎自身）。
            loadHistorySink.recordPlaybackEnded(track: currentTrack,
                                                at: transportDependencies.telemetry.nowPlayingElapsedTime())

            // Stop current playback and clean up
            await cleanupCurrentPlayback(resetTime: !preservePlaybackTime)
            guard isCurrentLoad(generation) else { return false }
            if nextTrack?.stableId != track.stableId {
                clearPreloadedNext()
            }

            // Reset timing state when loading a new track to ensure clean state for new sample rate
            if !preservePlaybackTime {
                seekTimeOffset = 0
                playbackTime = 0
                lastControlCenterUpdate = 0
            }

            nodeTimelineStartSampleTime = 0

            resetNowPlayingCachesForTrackChange()

            currentTrack = track
            playbackState = .loading

            // Volume control already set up in init

            do {
                // Stop accessing previous security-scoped resource if any
                if let previousURL = currentSecurityScopedURL {
                    (loadSourceSeam ?? self).stopAccessingSecurityScopedResource(previousURL)
                    currentSecurityScopedURL = nil
                    AppLog.info(.general, "🔓 Stopped accessing previous security-scoped resource")
                }

                // Check if this is an external file with a bookmark (file may have moved)
                var url: URL

                if let resolvedURL = await (loadSourceSeam ?? self).resolveBookmarkForTrack(track) {
                    guard isCurrentLoad(generation) else { return false }

                    // Bookmark found and resolved - use the current location
                    AppLog.info(.general, "📍 Using resolved bookmark location: \(resolvedURL.path)")
                    url = resolvedURL

                    // Start accessing security-scoped resource for external files
                    guard (loadSourceSeam ?? self).startAccessingSecurityScopedResource(url) else {
                        AppLog.error(.general, "❌ Failed to start accessing security-scoped resource")
                        throw PlayerError.fileNotFound
                    }

                    // Store URL to stop access later
                    currentSecurityScopedURL = url
                    AppLog.info(.general, "🔐 Started accessing security-scoped resource for external file")
                } else {
                    // No bookmark - use path from database（存储形态 → 绝对 URL，唯一入口）
                    url = LibraryRoot.absoluteURL(forStoredPath: track.path)
                }

                guard isCurrentLoad(generation) else { return false }

                // Remove file protection to prevent background stalls
                (loadSourceSeam ?? self).removeFileProtection(at: url)

                guard (loadSourceSeam ?? self).fileExists(atPath: url.path) else {
                    // D3 打点：失败分支不再只有 fileNotFound —— 把库内 path 原文、当前
                    // Documents 前缀与存在性结果一起落盘，重装类问题好一眼定位。
                    // 2026-09-22 曲库文件夹化：打点补全**绝对 URL + 相对路径 + 曲库根**
                    // 三者（只有一条绝对路径时看不出问题是「换容器」还是「相对路径解错」）。
                    let musicRoot = LibraryRoot.musicRootURL().path
                    let relative = LibraryRoot.relativePath(forStoredPath: track.path) ?? "(曲库根外)"
                    AppLog.error(.general, "❌ Playback file not found: track.path=\(track.path)"
                        + " · relative=\(relative)"
                        + " · absolute=\(url.path)"
                        + " · libraryRoot=\(musicRoot)"
                        + " · resolved=\(url.path)"
                        + " · existsAtTrackPath=\(FileManager.default.fileExists(atPath: LibraryRoot.absolutePath(forStoredPath: track.path)))")
                    throw PlayerError.fileNotFound
                }

                // Remember whether the PREVIOUS track played through SFBAudioEngine -
                // the session/engine reset below is only needed for that switch
                let wasUsingSFBEngine = usingSFBEngine

                // 单一路由判据（B1b）：native / 解码源 / DSD-SFB。
                switch PlaybackSourceRoute.route(for: url) {
                case .sfbDSD:
                    AppLog.info(.general, "🚀 PlayerEngine delegating to SFBAudioEngine: \(url.lastPathComponent)")

                    do {
                        try Task.checkCancellation()
                        // Delegate to SFBAudioEngine（B1b 起只剩 DSD：dsf/dff）
                        try await (engineHandoffSeam ?? self).sfbLoadAndPlay(url: url)
                        guard isCurrentLoad(generation) else {
                            (engineHandoffSeam ?? self).sfbStop()
                            return false
                        }
                        usingSFBEngine = true

                        // SFB 引擎不支持变速：切到 Opus/DSD 曲目时若之前设了倍速，
                        // 复位 UI 显示（否则倍速静默失效而 UI/跟唱仍显示倍速档，
                        // 2026-08-29 审计 #7）。
                        if currentPlaybackRate != 1.0 {
                            AppLog.warn(.general, "⚠️ SFBAudioEngine 不支持倍速（currentPlaybackRate=\(currentPlaybackRate)）——复位跟唱倍速显示")
                            KaraokeController.shared.resetSpeedForUnsupportedEngine()
                        }

                        // Note: SFBAudioEngine now handles its own native EQ setup

                        // Sync duration from SFB engine（CUE 虚拟曲目按窗口长度对外）。
                        let sfbFileDuration = (engineHandoffSeam ?? self).sfbDuration
                        duration = applyCueDuration(for: track, fileDuration: sfbFileDuration)
                        if let window = cueWindow(for: track) {
                            // SFB 不支持段长控制：载入后先 seek 到窗口起点，到终点由
                            // 播放计时器判定「一曲结束」（与既有 SFB 曲终判定同一路径）。
                            try (engineHandoffSeam ?? self).sfbSeek(to: window.start)
                            playbackTime = 0
                        }
                        isPlaying = (engineHandoffSeam ?? self).sfbIsPlaying
                        AppLog.info(.general, "🔄 PlayerEngine duration synced from SFBAudioEngine: \(duration)s")

                        AppLog.info(.general, "✅ Delegated to SFBAudioEngine: \(url.lastPathComponent)")
                    } catch {
                        AppLog.error(.general, "❌ SFBAudioEngine delegation failed: \(error)")
                        // DSD 的 "native fallback" 分支已删除（2026-09-12 审计 P8）：
                        // openNativeAudioFile 对 dsf/dff 无条件抛 3001，该分支**构造上必失败**
                        // （\(error) 只留下一条误导日志：“Attempting native playback fallback”），
                        // 删除是行为等价的：统一由这里 rethrow，交 performLoadTrack 的 catch
                        // 给出用户可见错误（不再静默）。
                        usingSFBEngine = false
                        throw error
                    }
                case .nativeFile:
                    // Use your existing native implementation for FLAC, MP3, WAV, AAC
                    usingSFBEngine = false

                    if let preloadedAudioFile = takePreloadedAudioFile(for: track) {
                        audioFile = preloadedAudioFile
                        AppLog.info(.general, "⚡ Using preloaded native audio file: \(url.lastPathComponent)")
                    } else {
                        let loadedAudioFile = try await (loadSourceSeam ?? self)
                            .openNativeAudioFile(at: url, qos: .userInitiated)
                        guard isCurrentLoad(generation) else { return false }
                        audioFile = loadedAudioFile
                    }

                    guard let audioFile = audioFile else {
                        throw PlayerError.invalidAudioFile
                    }

                    duration = applyCueDuration(
                        for: track,
                        fileDuration: Double(audioFile.length) / audioFile.processingFormat.sampleRate
                    )
                case .decodedSFB:
                    usingSFBEngine = false
                    // 解码路由不写 audioFile（它与 decodedSource 互斥）：清掉上一首的残留，
                    // 否则 play() 会误以为还在 native 文件上。
                    audioFile = nil
                    // 只准备、不落地：旧载入被取消时不能把解码源留在属性上。
                    let prepared = try await (loadSourceSeam ?? self).prepareDecodedSource(
                        at: url, track: track, wasUsingSFBEngine: wasUsingSFBEngine
                    )
                    guard isCurrentLoad(generation) else { return false }
                    decodedSource = prepared.source
                    decodedTargetFormat = prepared.format
                    duration = applyCueDuration(for: track, fileDuration: prepared.duration)
                }

                guard isCurrentLoad(generation) else { return false }

                // Handle SFBAudioEngine specific setup
                if usingSFBEngine {
                    if !preservePlaybackTime {
                        playbackTime = 0
                    }
                    // Audio session already configured in SFBAudioEngineManager.loadAndPlay()
                    // Don't call configureAudioSession() again to avoid overriding DoP settings
                } else if decodedSource == nil {
                    // Native setup (already handled above)
                    // audioFile 是属性（optional）：上方 if/else 加载块内的 guard 绑定
                    // 作用域到不了这里，重新绑定避免强解包（2026-08-29 审计 #2）。
                    guard let audioFile = audioFile else {
                        AppLog.warn(.general, "⚠️ audioFile became nil before native graph setup")
                        return false
                    }
                    if !preservePlaybackTime {
                        playbackTime = 0
                    }

                    // Reset session/engine ONLY when switching from SFBAudioEngine
                    // (DoP/DSD config is incompatible with native AVAudioEngine).
                    // Running these on every native track change meant 5 blocking
                    // XPC calls plus a full engine rebuild per song - the main
                    // source of UI freezes when starting a song.
                    if wasUsingSFBEngine {
                        await (engineHandoffSeam ?? self).resetAudioSessionForNative()
                        (engineHandoffSeam ?? self).resetAudioEngineForNative()
                    }

                    // Activate the final route before building the graph. In a
                    // CarPlay launch, the inactive session can still report the
                    // phone speaker's format; constructing against that format and
                    // then activating CarPlay can crash AVAudioEngine.
                    transportDependencies.audioSession.ensureAudioSessionSetup()
                    do {
                        try transportDependencies.audioSession.activateAudioSession()
                    } catch {
                        AppLog.warn(.general, "⚠️ Could not activate native audio session before graph setup: \(error)")
                    }

                    // 用上方 guard 绑定的局部 audioFile，不用属性强解包：中间隔了
                    // await resetAudioSessionForNative()，并发 loadTrack 失败路径可能把
                    // 属性置 nil（2026-08-29 审计 #2）。
                    await (engineHandoffSeam ?? self).configureAudioSession(for: audioFile.processingFormat)
                    transportDependencies.audioGraph.ensureAudioEngineSetup(with: audioFile.processingFormat)
                }

                guard isCurrentLoad(generation) else { return false }

                // Ensure remote commands are set up for Control Center
                transportDependencies.telemetry.ensureRemoteCommandsSetup()

                // Force immediate Control Center update with new track info and reset timing.
                // 首次发布前有界等封面（≤500ms）：CarPlay 多数只在元数据变化时读一次，
                // 先发无图信息再补图 = 一路空白。超时则用兜底图先发，真图到位后走补发。
                await (loadFinishingSeam ?? self).awaitFirstArtworkForCurrentTrack()
                guard isCurrentLoad(generation) else { return false }
                // 切曲跳静音（默认关）：只调本曲起播位置；SFB 引擎在 loadAndPlay 内已起播，跳过。
                if !preservePlaybackTime, !usingSFBEngine, decodedSource == nil {
                    // 解码路由与迁移前的 SFB 行为对齐：不走 native 的跳静音起播调整。
                    await (loadFinishingSeam ?? self).applySkipSilenceStartIfNeeded(track: track, url: url)
                    guard isCurrentLoad(generation) else { return false }
                }
                lastControlCenterUpdate = 0
                transportDependencies.telemetry.updateNowPlayingInfoEnhanced()

                playbackState = usingSFBEngine && isPlaying ? .playing : .stopped
                if usingSFBEngine && isPlaying {
                    transportDependencies.telemetry.startPlaybackTimer()
                    transportDependencies.telemetry.updateWidgetData()
                }
                isLoadingTrack = false
                return true

            } catch is CancellationError {
                if isCurrentLoad(generation) {
                    playbackState = .stopped
                    isLoadingTrack = false
                    audioFile = nil
                    clearDecodedPlayback()
                }
                return false
            } catch {
                AppLog.error(.general, "Failed to load track: \(error)")
                if isCurrentLoad(generation) {
                    playbackState = .stopped
                    isLoadingTrack = false
                    audioFile = nil
                    clearDecodedPlayback()
                    // 用户可见错误（2026-09-12 审计 P8）：原来只 print，playTrack 拿到 false
                    // 直接 return → 用户侧只有“点了不播”。
                    reportPlaybackFailure(
                        PlaybackFailureMessage.messageKey(pathExtension: LibraryRoot.absoluteURL(forStoredPath: track.path).pathExtension).localized
                    )
                }
                return false
            }
        }

        func openNativeAudioFile(at url: URL, qos: DispatchQoS.QoSClass = .userInitiated) async throws -> AVAudioFile {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: qos).async {
                    do {
                        AppLog.info(.general, "🎵 Loading native audio file: \(url.lastPathComponent)")

                        let fileExtension = url.pathExtension.lowercased()
                        if fileExtension == "dsf" || fileExtension == "dff" {
                            AppLog.warn(.general, "⚠️ DSD file rejected by SFBAudioEngine - may be due to sample rate or format incompatibility")

                            let dsdError = NSError(domain: "PlayerEngine", code: 3001, userInfo: [
                                NSLocalizedDescriptionKey: "DSD file not supported",
                                NSLocalizedFailureReasonErrorKey: "This DSD file has a sample rate that is too high for playback.",
                                NSLocalizedRecoverySuggestionErrorKey: "Try converting this DSD file to a lower sample rate (DSD64) or to a PCM format like FLAC.",
                            ])
                            continuation.resume(throwing: dsdError)
                            return
                        }

                        guard FileManager.default.fileExists(atPath: url.path) else {
                            continuation.resume(throwing: PlayerError.fileNotFound)
                            return
                        }

                        let audioFile = try AVAudioFile(forReading: url)
                        AppLog.info(.general, "✅ Native AVAudioFile loaded successfully: \(url.lastPathComponent)")
                        continuation.resume(returning: audioFile)
                    } catch {
                        AppLog.error(.general, "❌ Failed to load native AVAudioFile: \(error)")
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        private func takePreloadedAudioFile(for track: Track) -> AVAudioFile? {
            guard nextTrack?.stableId == track.stableId, let preloaded = nextAudioFile else {
                return nil
            }

            nextAudioFile = nil
            nextTrack = nil
            nextTrackIndex = nil
            preloadNextTask = nil
            isPreloadingNext = false
            gaplessScheduled = false
            return preloaded
        }

        func clearPreloadedNext() {
            // 已武装但尚未开淡的候选作废；fading/committed 由各自调用方处理。
            cancelArmedCrossfade()
            preloadNextTask?.cancel()
            preloadNextTask = nil
            nextAudioFile = nil
            nextTrack = nil
            nextTrackIndex = nil
            isPreloadingNext = false
            gaplessScheduled = false
            nextTimelineStartSampleTime = nil
        }
        func cleanupCurrentPlayback(resetTime: Bool = false) async {
            AppLog.info(.general, "🧹 Cleaning up current playback")

            cancelEngineConfigurationRecovery()
            // Stopping AVAudioPlayerNode invokes outstanding completion handlers.
            // Invalidate them first so an old phone/CarPlay selection cannot be
            // mistaken for a natural track end while the replacement loads.
            (queueSeam ?? self).cancelPendingCompletions()
            // 解码路由：释放上一首的解码源（流水线已随代次作废）。
            (teardownSeam ?? self).clearDecodedPlayback()

            // Stop accessing security-scoped resource if any
            if let securedURL = currentSecurityScopedURL {
                securedURL.stopAccessingSecurityScopedResource()
                currentSecurityScopedURL = nil
                AppLog.info(.general, "🔓 Stopped accessing security-scoped resource during cleanup")
            }

            // Stop timer first
            (teardownSeam ?? self).stopPlaybackTimer()

            // Stop appropriate audio engine
            if usingSFBEngine {
                AppLog.info(.general, "🛑 Stopping SFBAudioEngine")
                (teardownSeam ?? self).stopSFBAudio()
            } else {
                // Stop both crossfade decks
                (queueSeam ?? self).stopAllCrossfadeDecks()
            }

            // NEVER deactivate session during cleanup - this causes 30-second suspension on iOS 18

            // Reset state
            isPlaying = false
            if resetTime { playbackTime = 0 }        // was unconditional

            // Keep audio engine running for next playback
            // Don't stop the engine here as it causes the error message
            // 2026-08-29 审计 #6：删除固定 10ms 盲睡（每次切歌都付；playerNode.stop()/
            // AVAudioEngine API 均同步，无明确事件可等。若后续出现竞态，应等待明确事件而非盲睡）
        }
    }
#endif
