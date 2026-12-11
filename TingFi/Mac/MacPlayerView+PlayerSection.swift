//
//  MacPlayerView+PlayerSection.swift
//  TingFi
//
//  MacPlayerView 分片（2026-09-21 从 MacPlayerView.swift 原样搬出，纯搬家，无逻辑变更）：
//  播放区（封面/曲目信息/进度条/控制条/频谱）+ 频谱 tap 生命周期 + 收藏态 / 睡眠定时器。
//  同族文件：
//    · Mac/MacPlayerView.swift      — 主片：视图壳（stored property + body）+ 歌词交互 + 播放顺序
//    · Mac/MacQueuePanelView.swift  — 播放队列面板（独立顶层类型）
//
//  ⚠️ 可见性：被主片 `body` 引用的成员（playerSection / updateSpectrumTap）为 internal（原 `private`）。
//

import SwiftUI
extension MacPlayerView {
    // MARK: - Player section

    /// 分片：跨文件可见（原 private）
    /// - Parameter availableSize: 右栏详情区实测尺寸（不是播放区自身高度，避免布局反馈环，
    ///   口径见 MacPlayerMetrics 文件头）。只用于封面边长，字号/间距/圆角一律不跟着变。
    func playerSection(availableSize: CGSize) -> some View {
        // 封面边长随详情区缩放（240 – 360，8pt 量化）；其余元素尺寸保持不变
        let artworkSide = MacPlayerMetrics.artworkSide(
            containerWidth: availableSize.width,
            containerHeight: availableSize.height
        )
        // 三排统一内容宽度（2026-12-09 用户报「三排宽度各不相同」）：
        // 单一事实源 MacPlayerMetrics.contentWidth，禁止视图层再写裸 420。
        // 用本次 body 实测的 availableSize（而不是 @State playerSectionWidth）：后者首帧还是 0，
        // 会让三排在打开播放页的瞬间从 240 跳到 420。
        let contentWidth = MacPlayerMetrics.contentWidth(availableWidth: availableSize.width)
        // 收起态固定项落位（音量最左、收藏/队列在右；口径见 MacToolbarCollapsedLayout）。
        let collapsedPlacement = MacToolbarCollapsedLayout.placement(
            toolbarSettings.collapsedPinnedControls,
            contentWidth: contentWidth
        )
        return VStack(spacing: DesignTokens.space16) {
            Spacer()

            // Artwork
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius16)
                    .fill(Color.gray.opacity(0.15))
                    .frame(width: artworkSide, height: artworkSide)
                    .shadow(radius: 8, y: 4)

                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: artworkSide, height: artworkSide)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
                } else {
                    Image(systemName: "music.note")
                        // 占位音符随封面等比缩放（240 宽时 60pt，保持原视觉比例）
                        .font(.system(size: artworkSide * 0.25))
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: artworkSide, height: artworkSide)

            // Track info（displayTrack：真实播放曲目优先；空闲时是「上次播放」占位）
            VStack(spacing: DesignTokens.space4) {
                Text(displayTrack?.displayTitle ?? "not_playing".localized)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Text(displayArtistName ?? "")
                    .font(.body)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                // 不可淡化格式明示（T6）；macOS 上 SFB 同格式相邻曲目仍可无缝，故只提淡化
                if let displayTrack {
                    FormatCapabilityNote(pathExtension: (displayTrack.path as NSString).pathExtension)
                }
                if isIdlePlaceholder {
                    // 只做标注，不改播放态：进度条仍停在 0:00，播放键点了才真正加载音频
                    Text("last_played_badge".localized)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, DesignTokens.space8)
                        .padding(.vertical, DesignTokens.space2)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                } else if displayTrack == nil, idleResolved {
                    Text("idle_empty_hint".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }
            }

            // Progress bar
            VStack(spacing: DesignTokens.space4) {
                // A-B 刻度带（进度条正上方）：只在「有 A 点 / 完整区间」时出现，
                // 切歌即清空（见下方 currentTrack 变更钩子）。高度固定 20pt
                // （字母 ~11 + 间隔 2 + 竖线 7），手势只占这一条，不压进度条滑块。
                if let aPoint = abLoopUI.draft.aPoint,
                   duration > 0,
                   displayTrack != nil,
                   !isIdlePlaceholder {
                    MacABLoopTicks(
                        aTime: aPoint,
                        bTime: abLoopUI.draft.bPoint,
                        duration: duration,
                        isLooping: abLoopUI.stage == .looping,
                        onPreviewA: { abLoopUI.previewDragA(to: $0) },
                        onPreviewB: { abLoopUI.previewDragB(to: $0) },
                        onCommit: { commitABTickDrag() }
                    )
                    .frame(height: DesignTokens.space20)
                }

                Slider(
                    value: Binding(
                        get: { isDragging ? (dragTime ?? playbackTime) : (isIdlePlaceholder ? 0 : playbackTime) },
                        set: { dragTime = $0 }
                    ),
                    // 占位态进度条停在 0:00：不把上次进度当本次进度，也不允许 seek（未加载音频）
                    in: 0 ... max(isIdlePlaceholder ? 0.01 : duration, 0.01),
                    onEditingChanged: { editing in
                        isDragging = editing
                        if !editing, let dragTime {
                            onSeek(dragTime)
                            self.dragTime = nil
                        }
                    }
                )
                .disabled(displayTrack == nil || isIdlePlaceholder || duration <= 0)

                HStack {
                    Text(MacTimeFormat.format(isDragging ? (dragTime ?? playbackTime) : (isIdlePlaceholder ? 0 : playbackTime)))
                    Spacer()
                    Text(MacTimeFormat.format(isIdlePlaceholder ? 0 : duration))
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .monospacedDigit()
            }
            .frame(maxWidth: contentWidth)

            // Controls：窄面板自动降档（2026-11-17 用户报缩窗后播放元素被裁出可视区）
            //
            // 2026-12-09 折叠容器（用户拍板，只改 macOS）：
            //   · 主 transport 留在原位（ZStack 居中，视觉与改动前一致）；
            //   · 右侧工具排整体搬到下一行的 MacPlayerToolbarDrawer，默认收起；
            //   · 收起态本行：音量（pin 时）在行最左，右侧留「收藏/队列 + A-B 徽标 + 展开箭头」。
            ZStack {
                // 最左：收起态音量（左缘与进度条 0:00 对齐；transport 仍居中）
                if !toolbarDrawerExpanded, !collapsedPlacement.leading.isEmpty {
                    HStack(spacing: DesignTokens.space12) {
                        ForEach(collapsedPlacement.leading, id: \.self) { control in
                            collapsedPinnedControl(control)
                        }
                        Spacer(minLength: DesignTokens.space0)
                    }
                }

                HStack(spacing: transportControlsSpacing) {
                    Button(action: onPrevious) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: DesignTokens.font22))
                    }
                    .buttonStyle(.plain)
                    // 占位态：队列没恢复时没有上一首可切（有队列则照常）
                    .disabled(displayTrack == nil || (isIdlePlaceholder && player.playbackQueue.isEmpty))

                    Button(action: handlePlayPause) {
                        Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: DesignTokens.font44))
                    }
                    .buttonStyle(.plain)
                    // 占位态可点：点了才真正加载音频并续播这首「上次播放」
                    .disabled(displayTrack == nil)

                    Button(action: onNext) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: DesignTokens.font22))
                    }
                    .buttonStyle(.plain)
                    .disabled(displayTrack == nil || (isIdlePlaceholder && player.playbackQueue.isEmpty))
                }

                // 右侧常驻：收起态固定项（箭头左边）+ A-B 徽标 + 展开/收起箭头
                HStack(spacing: DesignTokens.space12) {
                    Spacer(minLength: DesignTokens.space0)

                    if !toolbarDrawerExpanded {
                        // 固定项按内容宽度取舍：窄窗先整组隐藏图标（音量单独在左侧判定，
                        // 口径见 MacToolbarCollapsedLayout，可单测）。
                        ForEach(collapsedPlacement.trailing, id: \.self) { control in
                            collapsedPinnedControl(control)
                        }
                        if abLoopUI.showsBadgeWhenCollapsed {
                            MacABLoopBadge()
                        }
                    }

                    MacToolbarChevron(isExpanded: toolbarDrawerExpanded) {
                        toggleToolbarDrawer()
                    }
                }
            }
            // 本排整体宽 = contentWidth：transport 仍居中，chevron 贴本排右缘
            // （与进度条时间行的 4:59 右缘对齐），不再顶到整个右栏最右边。
            .frame(maxWidth: contentWidth)

            // 工具排（下一行）：默认收起（不插入 = 高度 0）；展开/收起 200ms 高度动画，
            // 尊重「减少动态效果」（reduceMotion 时直接切换）。
            if toolbarDrawerExpanded {
                MacPlayerToolbarDrawer(
                    showABLoopControls: toolbarSettings.showABLoopControls,
                    showSleepTimerButton: showSleepTimerButton,
                    canUseTrackControls: displayTrack != nil,
                    isFavorite: currentTrackIsFavorite,
                    onToggleFavorite: { toggleFavoriteTrack() },
                    onShowQueue: { showQueuePanel = true },
                    playOrderIcon: playOrderIcon,
                    playOrderTitle: playOrderTitle,
                    isPlayOrderActive: isPlayOrderActive,
                    onCyclePlayOrder: { player.cyclePlaybackOrderMode() },
                    volumeSliderMaxWidth: volumeSliderMaxWidth,
                    spacing: transportControlsSpacing,
                    contentWidth: contentWidth,
                    abLoop: abLoopUI
                )
                .transition(.opacity)
            }

            // 播放页频谱条（D4，web Visualizer 对齐——仅 native 引擎曲目有数据，
            // SFB 曲目 Opus/OGG/DSD 无 tap 数据源，自动隐藏；跟唱大画面时本区隐藏）
            if visualizerEnabled {
                MacVisualizerView()
                    .frame(maxWidth: contentWidth)
                    .frame(height: 44)
                    .padding(.top, DesignTokens.space2)
            }

            Spacer()
        }
        .padding(.top, DesignTokens.space24)
        .padding(.horizontal, DesignTokens.space32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 播放区宽度上报：窄面板降档（控制行间距 / 音量滑杆宽度）的依据
        .background(
            GeometryReader { geometry in
                Color.clear.preference(key: PlayerSectionWidthKey.self, value: geometry.size.width)
            }
        )
        .onPreferenceChange(PlayerSectionWidthKey.self) { width in
            playerSectionWidth = width
        }
        .onChange(of: player.isPlaying) { _, _ in
            updateSpectrumTap()
        }
        .onChange(of: displayTrack?.stableId) { _, _ in
            // 切歌（含空闲占位解析完成）：新曲目无数据 → 清空，避免挂上一首的旧频谱
            updateSpectrumTap(preservingFrozenFrame: false)
        }
        .onChange(of: player.currentTrack?.stableId) { _, _ in
            // 切歌：A-B 回到空闲并清空刻度（区间绑在旧曲目上，留着只会误导）
            abLoopUI.clear()
            player.clearTimeABLoop()
        }
        // 视图离场/回场收尾（2026-09-12 审计 L4）：修复前 tap 只由 isPlaying/切歌/
        // 设置变更驱动——主窗进迷你模式或播放页长期不可见时，音频线程 FFT 与
        // 30fps 主线程发布照旧跑。离场摘 tap（幂等），回场按当前状态重装。
        .onAppear {
            updateSpectrumTap()
            // A-B 镜像状态首次挂载时从引擎同步（引擎 coordinator 不参与观察）
            abLoopUI.seed(
                interval: player.timeABLoop.map { MacABInterval(start: $0.start, end: $0.end) }
            )
        }
        .onDisappear {
            // 离场摘 tap（幂等）省 CPU，但保留最后一帧（冻结）
            spectrumAnalyzer.freeze()
        }
    }

    /// 频谱 tap 生命周期：播放中且 native 引擎 → 装 mainMixer tap；否则按
    /// `preservingFrozenFrame` 决定冻结最后一帧还是清空。
    /// （SFB 曲目无 tap 数据源；暂停/切歌/关闭设置都走这里收尾）
    /// 分片：跨文件可见（原 private）
    /// - Parameter preservingFrozenFrame: 非播放态时是否保留最后一帧（true=冻结，false=清空）。
    ///   暂停事件 / 离场回场传 true；切歌传 false（新曲目无数据，避免挂旧频谱）。
    func updateSpectrumTap(preservingFrozenFrame: Bool = true) {
        guard visualizerEnabled else {
            spectrumAnalyzer.removeTap()
            return
        }
        if player.isPlaying, !player.usingSFBEngine {
            spectrumAnalyzer.ensureTap(engine: player.audioEngine)
        } else if preservingFrozenFrame, !player.usingSFBEngine {
            spectrumAnalyzer.freeze()
        } else {
            spectrumAnalyzer.removeTap()
        }
    }

    // MARK: - Favorite

    private var currentTrackIsFavorite: Bool {
        guard let track = displayTrack else { return false }
        return favoriteIds.contains(track.stableId)
    }

    // MARK: - Sleep timer

    /// 唯一控制器（组合根装配；视图层不再持有倒计时 Task / endDate）。
    private var sleepTimer: SleepTimerController {
        appCoordinator.sleepTimer
    }

    // MARK: - 窄面板降档（2026-11-17 用户报：缩窗后播放元素被裁出可视区）

    /// 面板窄于此宽度时控制行降档：间距 24 → 8（图标本身不缩，只有间距与音量滑杆让位）
    private static let playerSectionCompactWidth: CGFloat = 640
    /// 面板再窄于此宽度时音量滑杆再收一档
    private static let playerSectionTightWidth: CGFloat = 520

    /// 播放控制行间距：常规 24 / 紧凑 8
    private var transportControlsSpacing: CGFloat {
        playerSectionWidth > 0 && playerSectionWidth < Self.playerSectionCompactWidth
            ? DesignTokens.space8
            : DesignTokens.space24
    }

    /// 音量滑杆宽度上限：常规 100 / 窄面板 48（内部还可压缩到 44）
    private var volumeSliderMaxWidth: CGFloat {
        playerSectionWidth > 0 && playerSectionWidth < Self.playerSectionTightWidth
            ? DesignTokens.space48
            : DesignTokens.space100
    }

    // MARK: - 播放工具栏折叠容器（2026-12-09）

    /// 展开 / 收起：状态写 UserDefaults 全局记忆（不跟窗口）；200ms 高度动画，
    /// 尊重系统「减少动态效果」（打开时直接切换，不做动画）。
    private func toggleToolbarDrawer() {
        let next = !toolbarDrawerExpanded
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            toolbarDrawerExpanded = next
        }
        MacPlayerToolbarDrawerState.saveExpanded(next)
    }

    /// 收起态 transport 行右侧的固定项（可见项口径见 MacPlayerToolbarDrawerModel）。
    @ViewBuilder
    private func collapsedPinnedControl(_ control: MacToolbarPinnedControl) -> some View {
        switch control {
        case .favorite:
            MacFavoriteToolbarButton(
                isFavorite: currentTrackIsFavorite,
                isDisabled: displayTrack == nil,
                onToggle: { toggleFavoriteTrack() }
            )
        case .queue:
            MacQueueToolbarButton(
                isDisabled: displayTrack == nil || player.playbackQueue.isEmpty,
                onShow: { showQueuePanel = true }
            )
        case .volume:
            // 收起态空间紧：滑杆收到最窄一档（MacVolumeControl 内部还有 44pt 下限）
            MacVolumeControl(sliderMaxWidth: DesignTokens.space64)
        }
    }

    // MARK: - A-B 刻度拖动（松手才写引擎）

    /// 刻度拖动松手：把预览中的 A / B 写成引擎区间；只有 A 点时无区间可写。
    private func commitABTickDrag() {
        guard let interval = abLoopUI.interval else { return }
        guard player.setTimeABLoop(start: interval.start, end: interval.end) else {
            // 引擎拒绝：按引擎现状回灌，避免界面停在一个不生效的区间
            abLoopUI.seed(
                interval: player.timeABLoop.map { MacABInterval(start: $0.start, end: $0.end) }
            )
            return
        }
        player.setTimeABLoopEnabled(true)
    }

    /// 收藏切换（抽屉内与收起态固定项共用；失败提示仍走原入口，行为不变）。
    private func toggleFavoriteTrack() {
        guard let track = displayTrack else { return }
        do {
            try appCoordinator.toggleFavorite(trackStableId: track.stableId)
        } catch {
            AppLog.error(.ui, "❌ MacPlayerView toggleFavorite failed: \(error)")
            MacM3UActions.showAlert(
                style: .warning,
                title: "feedback_favorite_failed".localized,
                message: error.localizedDescription
            )
        }
    }
}

// MARK: - A-B 刻度带（进度条上方）

/// 刻度带上的两根可拖动竖线。
private enum MacABTickHandle: Equatable {
    case a
    case b
}

/// 进度条正上方的 A / B 刻度带（2026-12-09 用户拍板；同日视觉升级为方案 A）。
///
/// 纯几何换算在 `MacABTickGeometry`（模型文件，可单测）；本视图只做绘制与手势：
/// · 两根胶囊刻度（常态 3pt / 拖动 4pt），顶部挂 A / B 字母帽，循环中两线之间铺一层
///   低透明度强调色的圆角胶囊；
/// · 按住竖线左右拖动改 A / B（实时预览，松手由宿主写引擎）；
/// · 拖动中加宽、转强调色、轻微放大并外发光；A 不越过 B、B 不越过 A（模型侧夹在对面 ±0.1s）。
///
/// 刻度带独占进度条上方一条固定高度（20pt），命中区只占这一条、不覆盖滑块。
/// 字母用 `offset` 上移绘制、不参与宽度计算：命中区恒为 16pt 且居中在刻度 x 上。
struct MacABLoopTicks: View {
    let aTime: TimeInterval
    let bTime: TimeInterval?
    let duration: TimeInterval
    let isLooping: Bool
    let onPreviewA: (TimeInterval) -> Void
    let onPreviewB: (TimeInterval) -> Void
    let onCommit: () -> Void

    @Environment(\.appAccentColor) private var appAccentColor
    @State private var draggingHandle: MacABTickHandle?

    /// Slider 滑块半径造成的可视轨道内缩（经验值，真机可能微调）
    private static let trackInset: CGFloat = DesignTokens.space10
    /// 把手命中区宽度（竖线居中，左右留余量）
    private static let handleHitWidth: CGFloat = DesignTokens.space16
    /// 胶囊刻度宽度：常态 3pt（无对应 space 档，单独定义）/ 拖动 4pt
    private static let lineWidth: CGFloat = 3
    private static let activeLineWidth: CGFloat = DesignTokens.space4
    /// 竖线高度：band 20 − 字母行高 ~11 − 间隔 2 = 7，底边贴 band 下沿（紧邻滑块）
    private static let lineHeight: CGFloat = 7
    /// 拖动中的轻微放大倍率
    private static let dragScale: CGFloat = 1.1
    /// 拖动起落/放大回收的短动画（计算属性，避免持有非 Sendable 的静态共享值）
    private static var dragAnimation: Animation { .easeOut(duration: 0.12) }
    private static let coordinateSpaceName = "macPlayerABTicks"

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack(alignment: .bottomLeading) {
                if isLooping, let bTime, bTime > aTime {
                    let startX = x(for: aTime, width: width)
                    let endX = x(for: bTime, width: width)
                    // 圆角胶囊而非直角块：与两根刻度同一基线、同一高度（lineHeight），
                    // A/B 圆头刻度 + 中间同高圆角横条连成一段；字母整块浮在填充上方，
                    // 不会有水平边缘横切文字。用 Capsule 后短区间两端也不会被削成硬直角。
                    Capsule()
                        .fill(appAccentColor.opacity(0.18))
                        .frame(
                            width: max(endX - startX, DesignTokens.space0),
                            height: Self.lineHeight
                        )
                        .offset(x: startX)
                        .allowsHitTesting(false)
                }
                tickHandle(.a, time: aTime, width: width, height: height)
                if let bTime {
                    tickHandle(.b, time: bTime, width: width, height: height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .coordinateSpace(name: Self.coordinateSpaceName)
        }
    }

    private func tickHandle(
        _ which: MacABTickHandle,
        time: TimeInterval,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let isActive = draggingHandle == which
        // 字母帽：非激活走 .secondary，拖动中 / 循环中走强调色
        let isEmphasized = isActive || isLooping
        let hitWidth = Self.handleHitWidth
        return ZStack(alignment: .bottom) {
            Capsule()
                // 非拖动态用比次级文字再亮一档的灰：两根线要能看见、又不抢滑块
                .fill(isActive ? appAccentColor : Color.primary.opacity(0.45))
                .frame(
                    width: isActive ? Self.activeLineWidth : Self.lineWidth,
                    height: Self.lineHeight
                )
                .scaleEffect(isActive ? Self.dragScale : 1, anchor: .bottom)
                .shadow(
                    color: appAccentColor.opacity(isActive ? 0.4 : DesignTokens.space0),
                    radius: DesignTokens.radius4,
                    x: DesignTokens.space0,
                    y: DesignTokens.space0
                )

            // 字母用 offset 上移：不占宽度（命中区恒 16pt、水平居中于刻度 x），
            // 也不参与 ZStack 的高度分配
            Text(which == .a ? "A" : "B")
                .font(.system(size: DesignTokens.font9, weight: .semibold))
                .foregroundStyle(isEmphasized ? appAccentColor : Color.secondary)
                .fixedSize()
                .offset(y: -(Self.lineHeight + DesignTokens.space2))
                // 纯装饰：A/B 语义已由外层 accessibilityLabel 表达
                .accessibilityHidden(true)
        }
        .frame(width: hitWidth, height: height, alignment: .bottom)
        .animation(Self.dragAnimation, value: isActive)
        .contentShape(Rectangle())
        .offset(x: x(for: time, width: width) - hitWidth / 2)
        .gesture(dragGesture(which, width: width))
        .accessibilityLabel(
            (which == .a ? "ab_loop_tick_a_label" : "ab_loop_tick_b_label").localized
        )
    }

    private func dragGesture(_ which: MacABTickHandle, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                draggingHandle = which
                let fraction = MacABTickGeometry.fraction(
                    atX: value.location.x,
                    trackWidth: width,
                    inset: Self.trackInset
                )
                let time = MacABTickGeometry.time(forFraction: fraction, duration: duration)
                if which == .a {
                    onPreviewA(time)
                } else {
                    onPreviewB(time)
                }
            }
            .onEnded { _ in
                draggingHandle = nil
                onCommit()
            }
    }

    private func x(for time: TimeInterval, width: CGFloat) -> CGFloat {
        MacABTickGeometry.tickX(
            fraction: MacABTickGeometry.fraction(forTime: time, duration: duration),
            trackWidth: width,
            inset: Self.trackInset
        )
    }
}

/// 播放区宽度上报（PreferenceKey 而非各控件各挂 GeometryReader）
private struct PlayerSectionWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
