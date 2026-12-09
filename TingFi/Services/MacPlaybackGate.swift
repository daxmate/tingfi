//  MacPlaybackGate.swift
//  TingFi
//
//  macOS 播放链路的纯决策逻辑（平台无关，可单测）：
//  - canStartPlayback：play() 的前置条件（audioFile 已加载、非 loading 中、非 loading 态）
//  - segmentPlan：scheduleSegment 的帧范围校验与剩余帧计算
//  - canResumeFromSavedPosition：恢复播放时的位置有效性
//  - shouldHandleSegmentFinished：segment completion 是否应触发曲目结束
//  - clampedLyricsHeight：歌词面板拖动高度规整（分隔条拖动 / 松手持久化）
//    （seek/play 前 cancelPendingCompletions 使旧 completion 失效的判定核心）
//
//  设计遵循 InterruptionResumePolicy 模式：决策抽纯函数，引擎只执行不决策。
//  2026-08-31 立：macOS 首测暴露"能编译但行为错"类 bug，决策逻辑必须有防回归测试。
//  2026-09-01 增：macOS seek 漏 cancelPendingCompletions → playerNode.stop() 触发旧
//   completion → 误判播完 → handleTrackEnd 停播（用户实测：点歌词/上下句首次不播放，
//   二次点击才播）。判定逻辑上收为纯函数锁定，防再次被拆散。
//

import AVFoundation
import CoreGraphics
import Foundation

enum MacPlaybackGate {
    /// play() 前置条件：native 路径能否真正开始播放。
    /// - audioFileLoaded：当前已加载音频文件
    /// - isLoadingTrack：加载任务进行中
    /// - playbackState：当前播放状态（.loading 时跳过，避免与加载竞争）
    static func canStartPlayback(audioFileLoaded: Bool, isLoadingTrack: Bool, playbackStateIsLoading: Bool) -> Bool {
        audioFileLoaded && !isLoadingTrack && !playbackStateIsLoading
    }

    /// scheduleSegment 的帧计划。与 PlayerEngine.scheduleSegment 的 guard 链一一对应：
    ///   engine running / startFrame 有效 / remaining > 0 / remaining 不超 AVAudioFrameCount.max
    static func segmentPlan(
        engineIsRunning: Bool,
        startFrame: Int64,
        fileLength: Int64,
        maxFrameCount: Int64
    ) -> SegmentPlanResult {
        guard engineIsRunning else { return .failure(.engineNotRunning) }
        guard startFrame >= 0 && startFrame < fileLength else { return .failure(.invalidStartFrame) }
        let remaining = fileLength - startFrame
        guard remaining > 0 else { return .failure(.noRemainingFrames) }
        guard remaining <= maxFrameCount else { return .failure(.exceedsMaxFrameCount) }
        return .success(frameCount: remaining)
    }

    enum SegmentPlanResult: Equatable {
        case success(frameCount: Int64)
        case failure(SegmentPlanFailure)

        enum SegmentPlanFailure: Equatable {
            case engineNotRunning
            case invalidStartFrame
            case noRemainingFrames
            case exceedsMaxFrameCount
        }
    }

    /// segment completion 是否应触发曲目结束（handleMacSegmentFinished 的判定核心）。
    /// 语义：completion 只属于「当前调度代 + 正在播放 + 当前曲目」时才有效。
    /// - generation：completion 回调携带的调度代（scheduleSegment 时捕获的 scheduleGeneration）
    /// - scheduleGeneration：当前调度代（seek/play 前 cancelPendingCompletions() 会 +1）
    /// - isPlaying：当前是否在播放
    /// - completionTrackId / currentTrackId：completion 所属曲目与当前曲目（nil 兼容）
    ///
    /// 防回归背景（2026-09-01）：macOS seek() 曾漏调 cancelPendingCompletions()，
    /// playerNode.stop() 触发旧 segment 的 completion 时 generation 仍与当前代相等，
    /// 误判"这段播完了"→ handleTrackEnd 停播/切歌，导致"点歌词/上下句首次不播放"。
    static func shouldHandleSegmentFinished(
        generation: UInt64,
        scheduleGeneration: UInt64,
        isPlaying: Bool,
        completionTrackId: String?,
        currentTrackId: String?
    ) -> Bool {
        // 判定实现只有 `segmentFinishDecision` 一份（这里只是 legacy 布尔入口）。
        segmentFinishDecision(
            crossfadeIdle: true,
            deckIsActive: true,
            generationMatches: generation == scheduleGeneration,
            isPlaying: isPlaying,
            completionTrackId: completionTrackId,
            currentTrackId: currentTrackId
        ) == .handle
    }

    /// 段完成回调是否真的播到了本曲终点（只对 CUE 虚拟曲目启用）。
    ///
    /// 口径：`playbackTime` 是**曲目内相对时间**（cue = 文件位置 − start），
    /// `duration` 是**窗口时长**（end − start），两者同轴；只有 playbackTime 逼近
    /// duration 才算曲终，容忍一个 0.25s UI tick 的滞后。
    ///
    /// 背景（2026-12-09 真机）：cue 虚拟曲目点播后，段完成回调会**提前**到达
    /// （同一调度代内停止 / 重排节点会立刻回调），被当成曲终 → 一秒内连跳三首，
    /// 第三首之后才播到普通曲目。窗口终点才是本曲真正的终点（第 2 首应播 207s）。
    static func cueSegmentReachedEnd(
        playbackTime: TimeInterval,
        duration: TimeInterval,
        tolerance: TimeInterval = 0.5
    ) -> Bool {
        guard duration > 0 else { return true }
        return playbackTime >= duration - tolerance
    }

    // MARK: - 段完成回调的早退原因（2026-12-09 假播放排查）

    /// 段完成回调被哪道门禁拦下（`.handle` = 应进入曲终处理）。
    ///
    /// 背景（2026-12-09 真机 P0）：用户看到「按钮已是暂停态、进度条恒为 0、没有声音」，
    /// 日志只有 `✅ macOS playback started`，之后既无 segment finished 也无错误。
    /// 原先三处早退都没有日志，任何一处吞掉 completion 都会表现为「永远停在起点」，
    /// 与「压根没排上段」无法区分。判定上收成可枚举原因，回调只按原因打一行日志。
    enum SegmentFinishDecision: Equatable {
        case handle
        case crossfadeBusy
        case inactiveDeck
        case staleGeneration
        case notPlaying
        case trackChanged
    }

    static func segmentFinishDecision( // swiftlint:disable:this function_parameter_count
        crossfadeIdle: Bool,
        deckIsActive: Bool,
        generationMatches: Bool,
        isPlaying: Bool,
        completionTrackId: String?,
        currentTrackId: String?
    ) -> SegmentFinishDecision {
        guard crossfadeIdle else { return .crossfadeBusy }
        guard deckIsActive else { return .inactiveDeck }
        guard generationMatches else { return .staleGeneration }
        guard isPlaying else { return .notPlaying }
        if let completionTrackId, completionTrackId != currentTrackId {
            return .trackChanged
        }
        return .handle
    }

    // MARK: - 起播推进校验（假播放兜底，2026-12-09）

    /// 一次播放探针：engine / 节点 / 时钟三处的可观测事实（唯一采集结构）。
    struct PlaybackProbe: Equatable {
        let engineRunning: Bool
        let nodeAttached: Bool
        let nodePlaying: Bool
        let hasRenderTime: Bool
        let sampleTime: Int64?
    }

    /// `currentNodeSampleTime()` 为 nil 的**唯一**原因（nil = 有采样时间）。
    /// 与 `PlayerEngine.currentNodeSampleTime()` 的 guard 链逐条对应，顺序即判定顺序。
    static func sampleTimeBlocker(_ probe: PlaybackProbe) -> String? {
        if !probe.engineRunning { return "engine-not-running" }
        if !probe.nodeAttached { return "node-not-attached" }
        if !probe.nodePlaying { return "node-not-playing" }
        if !probe.hasRenderTime { return "no-render-time" }
        if probe.sampleTime == nil { return "no-player-time" }
        return nil
    }

    /// 两次采样之间 node 是否真的在推进。
    enum PlaybackProgressVerdict: Equatable {
        case advancing
        case stalled
    }

    static func progressVerdict(baseline: PlaybackProbe, later: PlaybackProbe) -> PlaybackProgressVerdict {
        // 任何一项不满足都说明「渲染链断了」——即使 isPlaying 仍为 true 也是假播放。
        guard sampleTimeBlocker(later) == nil, let laterTime = later.sampleTime else {
            return .stalled
        }
        guard let baseTime = baseline.sampleTime else {
            // 基线本来就读不到：只要求之后读到正数（起播 300ms 后早该 > 0）。
            return laterTime > 0 ? .advancing : .stalled
        }
        return laterTime > baseTime ? .advancing : .stalled
    }

    /// 校验结论 → 动作：不推进先重建一次，重建后仍不推进才回退停止态。
    enum StartVerificationAction: Equatable {
        case keepPlaying
        case rebuild
        case failToStopped
    }

    static func startVerificationAction(
        verdict: PlaybackProgressVerdict,
        recoveryAttempted: Bool
    ) -> StartVerificationAction {
        switch verdict {
        case .advancing: return .keepPlaying
        case .stalled: return recoveryAttempted ? .failToStopped : .rebuild
        }
    }

    /// play() 的起始位置决策：把「曲终 / seek 到末尾后残留的位置」规整为可播放起点。
    ///
    /// 背景（2026-09-12 审计 P1）：macOS 曲终后 playbackTime 停在 ≈ duration，seek 也允许
    /// 停在 duration；再点播放时 startFrame == file.length 被 segmentPlan 拒绝
    /// （.invalidStartFrame, MacPlaybackGate.swift 的帧计划）→ 没有调度也就没有 completion
    /// → 永远不会自愈，但 isPlaying 仍被置 true = 界面在播、实际无声。
    /// 决策上收为纯函数：位置不在 [1, fileLength) 内（末尾 / 越界 / 负值 / 0）一律回零重播。
    static func playStartPlan(requestedFrame: Int64, fileLength: Int64) -> PlayStartPlan {
        guard requestedFrame > 0, requestedFrame < fileLength else { return .restartFromStart }
        return .resume(frame: requestedFrame)
    }

    enum PlayStartPlan: Equatable {
        /// 暂停恢复：从该帧继续
        case resume(frame: Int64)
        /// 位置无效（末尾 / 越界 / 0 / 负值）：从头重播
        case restartFromStart
    }

    /// 起播时间轴：段起点帧换算出的两个位置值。
    /// - seekTimeOffset：文件内绝对位置（currentTimeForCurrentNativeFile 的起算点）
    /// - playbackTime：曲目内相对时间（进度条 / 曲终判定用的对外位置）
    struct PlaybackTimeline: Equatable {
        let seekTimeOffset: TimeInterval
        let playbackTime: TimeInterval
    }

    /// 段起点帧换算成起播时间轴（纯函数，有单测锁定）。
    ///
    /// 背景（2026-12-09 真机）：CUE 虚拟曲目（start 非 0）在 macOS 能正常出声，
    /// 但进度条一直停在 0、到段终点也不自动切歌。根因是 play() 的 .resume(frame)
    /// 分支只更新了 startFrame，没把 seekTimeOffset 设为该帧对应的文件内绝对时间。
    /// currentTimeForCurrentNativeFile() 从 seekTimeOffset(0) 起算文件位置，减去窗口
    /// 起点后为负 → clamp 成 0；段完成时 playbackTime 仍是 0，cueSegmentReachedEnd
    /// 判「早于窗口终点」→ 不切歌。段起点就是时间轴原点，漏了这步进度条与曲终判定
    /// 都会退化成 0。
    static func resumeTimeline(
        startFrame: AVAudioFramePosition,
        sampleRate: Double,
        windowStart: TimeInterval
    ) -> PlaybackTimeline {
        guard sampleRate > 0 else {
            return PlaybackTimeline(seekTimeOffset: max(0, windowStart), playbackTime: 0)
        }
        let seekTimeOffset = Double(startFrame) / sampleRate
        return PlaybackTimeline(
            seekTimeOffset: seekTimeOffset,
            playbackTime: max(0, seekTimeOffset - windowStart)
        )
    }

    // MARK: - 歌词大画面布局决策（2026-09-01 跟唱撑满 / 2026-09-06 双击纯放大拆分）

    /// 播放区是否隐藏（跟唱开启 或 双击放大歌词 时把空间让给歌词区）
    static func shouldHidePlayerSection(isKaraokeOn: Bool, isLyricsExpanded: Bool) -> Bool {
        isKaraokeOn || isLyricsExpanded
    }

    /// 歌词区是否撑满整个 detail 区域（跟唱/放大时；普通态用面板高度 330 可拖）
    static func shouldExpandLyrics(isKaraokeOn: Bool, isLyricsExpanded: Bool) -> Bool {
        isKaraokeOn || isLyricsExpanded
    }

    // MARK: - 歌词面板拖拽高度（播放页分隔条）

    /// 歌词面板最小高度
    static let lyricsPanelMinHeight: CGFloat = 140
    /// 分隔条上方播放区最小高度（容器高度扣掉后得到歌词上限）
    static let playerSectionMinHeight: CGFloat = 360
    /// 歌词上限的保底值（容器很矮时仍留出可拖空间）
    static let lyricsPanelMaxHeightFloor: CGFloat = 180

    /// 拖动中的歌词高度：起始高度 + 位移（向上拖 translation.height 为负 → 歌词变高）。
    /// 位移来自容器命名坐标空间，与分隔条自身位移无关（2026-11-03 修抖动）。
    static func clampedLyricsHeight(start: CGFloat, translation: CGFloat, containerHeight: CGFloat) -> CGFloat {
        clampedLyricsHeight(start - translation, containerHeight: containerHeight)
    }

    /// 把任意高度规整到 [140, max(180, containerHeight - 360)]。
    /// 松手时也走这里：保留拖动结束时的当前高度，只做 clamp（2026-11-03 修松手回弹）。
    static func clampedLyricsHeight(_ height: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let maxHeight = Swift.max(lyricsPanelMaxHeightFloor, containerHeight - playerSectionMinHeight)
        return Swift.min(Swift.max(height, lyricsPanelMinHeight), maxHeight)
    }

    // MARK: - 歌词面板「可用高度」（实测口径，2026-11-22）

    /// 面板之上内容**实测高度**留给歌词面板的可用空间。
    ///
    /// 背景（2026-11-22 高亮行偏下的真根因）：面板高度此前只用 `playerSectionMinHeight`（360）
    /// 这个常量估算上限，而播放区真实高度远大于它（封面 240 + 曲目信息 + 进度条 + 控制行 +
    /// 频谱 + 内边距）。于是面板 frame 溢出容器、底部被窗口裁掉；`MacLyricsView` 里的
    /// `GeometryReader` 量到的仍是**未裁的布局高度**，`scrollTo(anchor: .center)` 按它居中
    /// → 日志 delta=0，但高亮行在**可见**区域里偏下约 40–55pt。
    /// 因此上限必须来自实测：容器高 − 面板上方实测内容高。
    ///
    /// - Parameters:
    ///   - containerHeight: 播放页容器（播放区 + 分隔条 + 歌词面板）实测高度
    ///   - playerTopHeight: 面板之上内容的实测高度（播放区 + 分隔条）
    ///   - minHeight: 面板最小高度（容器极矮时保底，不返回负数）
    static func availableLyricsHeight(
        containerHeight: CGFloat,
        playerTopHeight: CGFloat,
        minHeight: CGFloat = lyricsPanelMinHeight
    ) -> CGFloat {
        Swift.max(minHeight, containerHeight - Swift.max(0, playerTopHeight))
    }

    /// 渲染用面板高度 = min(用户 / 记忆高度, 可用高度)，且不低于最小高度。
    ///
    /// 语义（2026-11-22 用户拍板）：用户值只表达「想要多高」的意图，窗口变小只压**渲染**值，
    /// 不改写用户值 —— 窗口再变大时面板能回到用户想要的高度。
    /// - Parameters:
    ///   - userHeight: 用户拖拽 / 记忆的面板高度
    ///   - available: 当前窗口实测可用高度（由 `availableLyricsHeight` 算出）
    ///   - minHeight: 面板最小高度（可用空间不足时取它）
    static func effectiveLyricsHeight(userHeight: CGFloat, available: CGFloat, minHeight: CGFloat) -> CGFloat {
        let capped = Swift.min(Swift.max(userHeight, minHeight), available)
        return Swift.max(minHeight, capped)
    }
}
