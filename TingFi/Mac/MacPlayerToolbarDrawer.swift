//
//  MacPlayerToolbarDrawer.swift
//  TingFi
//  TingFiMac target only.
//
//  播放页可折叠工具栏容器（2026-12-09 用户拍板：只改 macOS）：
//    · 主 transport（⏮ ⏸ ⏭）留在原位，行右侧常驻展开箭头（chevron）；
//    · 右侧工具排整体搬进 transport 的下一行（本文件），默认收起；
//    · 收起态：容器高度归 0；按设置可把 收藏 / 队列 / 音量 固定在 transport 行右侧；
//    · 收起态若 A-B 循环正在跑，transport 行挂一枚 `A-B` 徽标（不然用户以为播放器卡住）；
//    · A-B 组（设置打开才出现）在容器最后一组，用分隔线与上方隔开。
//
//  口径（可见项判定 / 打点校验 / 展开记忆）全在 MacPlayerToolbarDrawerModel.swift，
//  本文件只做视图与引擎转调。视图层不出现任何 `<Type>.shared`（棘轮契约）。
//

import SwiftUI

// MARK: - A-B 视图状态

/// A-B 组在视图层的镜像状态。
///
/// 为什么要镜像：引擎的 `timeABLoopCoordinator` 是 `@ObservationIgnored`（B19 设计，
/// 不参与 SwiftUI 观察），视图直接读 `player.timeABLoop` 不会随设置/清除刷新。
/// 这里只镜像「用户看到的 A/B 点与开关」，**回跳本身仍由引擎状态机负责**；
/// 打开容器时用 `seed(interval:isEnabled:)` 从引擎同步一次。
@Observable
final class MacABLoopUIState {
    private(set) var draft = MacABLoopDraft()
    private(set) var isEnabled = true

    var interval: MacABInterval? { draft.interval }

    /// 收起态徽标条件（口径在 Model 文件）。
    var showsBadgeWhenCollapsed: Bool {
        MacToolbarDrawerVisibility.showsABBadge(
            isExpanded: false,
            hasInterval: draft.interval != nil,
            isEnabled: isEnabled
        )
    }

    func seed(interval: MacABInterval?, isEnabled: Bool) {
        draft = MacABLoopDraft(aPoint: interval?.start, bPoint: interval?.end)
        self.isEnabled = isEnabled
    }

    func markA(_ time: TimeInterval) { draft.markA(time) }

    @discardableResult
    func markB(_ time: TimeInterval) -> Bool { draft.markB(time) }

    func canMarkB(at time: TimeInterval) -> Bool { draft.canMarkB(at: time) }

    func clear() { draft.clear() }

    func setEnabled(_ enabled: Bool) { isEnabled = enabled }
}

// MARK: - 文案

enum MacABLoopText {
    /// 「0:12 – 0:38」/「0:12 – –」/「未设区间」。
    static func intervalLabel(draft: MacABLoopDraft) -> String {
        if let interval = draft.interval {
            return String(
                format: "ab_loop_range_format".localized,
                MacTimeFormat.format(interval.start),
                MacTimeFormat.format(interval.end)
            )
        }
        if let a = draft.aPoint {
            return String(
                format: "ab_loop_range_pending_b_format".localized,
                MacTimeFormat.format(a)
            )
        }
        return "ab_loop_no_range".localized
    }
}

// MARK: - 折叠容器

/// 可折叠工具栏容器：transport 下一行的工具排 + 最后一组 A-B（条件显示）。
struct MacPlayerToolbarDrawer: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(AppCoordinator.self) private var appCoordinator
    @Environment(KaraokeController.self) private var karaoke
    @Environment(\.appAccentColor) private var appAccentColor
    /// 设置 → 播放 → 播放工具栏：显示片段循环（A-B）
    let showABLoopControls: Bool
    /// 睡眠定时按钮（设置开关，默认隐藏；搬进容器后行为不变）
    let showSleepTimerButton: Bool
    /// 当前展示曲目是否可用（displayTrack 非空；空闲占位不算）
    let canUseTrackControls: Bool
    /// 当前曲目是否已收藏
    let isFavorite: Bool
    /// 收藏切换（错误提示在宿主统一处理）
    let onToggleFavorite: () -> Void
    /// 打开队列面板
    let onShowQueue: () -> Void
    /// 播放顺序按钮四态（宿主 MacPlayerView 的口径）
    let playOrderIcon: String
    let playOrderTitle: String
    let isPlayOrderActive: Bool
    let onCyclePlayOrder: () -> Void
    /// 音量滑杆最大宽度（窄面板降档口径由宿主传入）
    let volumeSliderMaxWidth: CGFloat
    /// 工具排间距（宿主按面板宽度降档）
    let spacing: CGFloat
    /// 三排统一内容宽度（宿主传 `MacPlayerMetrics.contentWidth(availableWidth:)`）
    let contentWidth: CGFloat
    /// A-B 视图状态（宿主持有，收起后仍需驱动徽标）
    let abLoop: MacABLoopUIState

    /// 「B 点必须在 A 点之后」轻提示的显示时长
    private static let hintDurationNanos: UInt64 = 2_500_000_000

    @State private var abHint: String?
    @State private var hintTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: DesignTokens.space8) {
            controlRow

            if showABLoopControls {
                Divider()
                abLoopRow
            }
        }
        // 与进度条排 / 播放键排同宽：左缘贴内容左缘、右缘贴内容右缘
        .frame(maxWidth: contentWidth)
        .onDisappear { hintTask?.cancel() }
    }

    /// 工具排：控件用 Spacer 均匀铺满 contentWidth（2026-12-09 用户拍板
    /// 「按钮要分散以 space 的方式排列」）——第一个贴左缘、最后一个贴右缘，中间等分。
    ///
    /// 原布局的两条分隔线在这里会把等分间距切成不等份（用户草图也没有分隔线），
    /// 故随等分布局一并去掉。
    private var controlRow: some View {
        // 零间距也走令牌：UISpacingContract 禁裸 spacing 字面量（写 0 会命中）
        HStack(spacing: DesignTokens.space0) {
            playOrderButton
            Spacer(minLength: spacing)
            MacVolumeControl(sliderMaxWidth: volumeSliderMaxWidth)
            Spacer(minLength: spacing)
            favoriteButton
            if showSleepTimerButton {
                Spacer(minLength: spacing)
                sleepTimerMenu
            }
            Spacer(minLength: spacing)
            queueButton
            Spacer(minLength: spacing)
            karaokeButton
        }
    }

    // MARK: 工具按钮

    private var playOrderButton: some View {
        // 播放顺序四态：顺序 → 随机 → 循环列表 → 单曲循环
        // （shuffle 分支必须走 toggleShuffle()：保存/恢复 originalQueue，测试锁定）
        Button(action: onCyclePlayOrder) {
            Image(systemName: playOrderIcon)
                .font(.system(size: DesignTokens.font16))
        }
        .buttonStyle(.plain)
        .foregroundColor(isPlayOrderActive ? appAccentColor : .secondary)
        .help(playOrderTitle)
    }

    private var favoriteButton: some View {
        MacFavoriteToolbarButton(
            isFavorite: isFavorite,
            isDisabled: !canUseTrackControls,
            onToggle: onToggleFavorite
        )
    }

    private var queueButton: some View {
        MacQueueToolbarButton(
            isDisabled: !canUseTrackControls || player.playbackQueue.isEmpty,
            onShow: onShowQueue
        )
    }

    private var karaokeButton: some View {
        // 跟唱模式开关（双击歌词行的 iOS 语义在 Mac 上没有，给显式按钮）
        Button {
            karaoke.toggleKaraokeMode()
        } label: {
            Image(systemName: karaoke.isKaraokeOn ? "mic.fill" : "mic")
                .font(.system(size: DesignTokens.font16))
        }
        .buttonStyle(.plain)
        .foregroundColor(karaoke.isKaraokeOn ? appAccentColor : .secondary)
        .disabled(!canUseTrackControls)
        .help("karaoke_mode_help".localized)
    }

    // MARK: 睡眠定时

    /// 睡眠定时器（A5）：15/30/45/60/90 分钟与「播完当前曲停」；
    /// 状态与倒计时唯一事实源 = AppCoordinator.sleepTimer（双端共用）。
    /// 默认隐藏（对齐 iOS showSleepTimerButton=false），设置页可开启——搬进容器后行为不变。
    private var sleepTimerMenu: some View {
        let sleepTimer = appCoordinator.sleepTimer
        return Menu {
            Button(Localized.sleepTimer15Minutes) { sleepTimer.start(minutes: 15) }
            Button(Localized.sleepTimer30Minutes) { sleepTimer.start(minutes: 30) }
            Button(Localized.sleepTimer45Minutes) { sleepTimer.start(minutes: 45) }
            Button(Localized.sleepTimer60Minutes) { sleepTimer.start(minutes: 60) }
            // 新睡眠定时键直取 .localized：LocalizationHelper 已到结构预算上限（599/600 行）。
            Button("sleep_timer_90_minutes".localized) { sleepTimer.start(minutes: 90) }

            Divider()

            Button("sleep_timer_end_of_track".localized) { sleepTimer.startEndOfTrack() }

            if sleepTimer.isActive {
                Divider()
                if let minutes = sleepTimer.remainingMinutesDisplay {
                    Text(String(format: "sleep_timer_remaining_minutes".localized, minutes))
                } else if sleepTimer.isEndOfTrackMode {
                    Text("sleep_timer_end_of_track_active".localized)
                }
                Button(Localized.cancelSleepTimer, role: .destructive) { sleepTimer.cancel() }
            }
        } label: {
            // 图标恒为 outline（用户 2026-12-08：不要实心圆，激活时只要线变强调色）
            Image(systemName: "timer")
                .font(.system(size: DesignTokens.font16))
                // 配色挂在 label 上：Menu 外层 foregroundColor 会被菜单强调色覆盖
                .foregroundStyle(sleepTimer.isActive ? appAccentColor : Color.secondary)
        }
        // borderless Menu 的 label 渲染色由控件 tint 决定（label 内 foregroundStyle 会被它覆盖）
        .tint(sleepTimer.isActive ? appAccentColor : Color.secondary)
        .menuStyle(.borderlessButton)
        // 去掉系统下拉箭头（纯图标按钮，2026-12-08）
        .menuIndicator(.hidden)
        .help("sleep_timer".localized)
    }

    // MARK: A-B 组

    private var abLoopRow: some View {
        // 左组「A-B + 区间」贴内容左缘；右侧 设A / 设B / 清除 / 🔁 用 Spacer
        // 分散铺满到内容右缘（与工具排同一 contentWidth）。
        HStack(spacing: DesignTokens.space0) {
            Text("ab_loop_title".localized)
                .font(.caption)
                .foregroundColor(.secondary)

            Spacer(minLength: DesignTokens.space8)

            Text(MacABLoopText.intervalLabel(draft: abLoop.draft))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(abLoop.interval == nil ? .secondary : .primary)
                .help("ab_loop_interval_help".localized)

            if let abHint {
                Spacer(minLength: DesignTokens.space8)
                Text(abHint)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .transition(.opacity)
            }

            Spacer(minLength: DesignTokens.space16)

            abActionButton("ab_loop_set_a", isActive: false, isDisabled: player.currentTrack == nil) {
                abLoop.markA(player.playbackTime)
            }

            Spacer(minLength: DesignTokens.space12)

            abActionButton(
                "ab_loop_set_b",
                isActive: false,
                // B 必须 > A：没有 A 点或播放位置还没越过 A 点时禁用
                isDisabled: player.currentTrack == nil || !abLoop.canMarkB(at: player.playbackTime)
            ) {
                applyMarkB()
            }

            Spacer(minLength: DesignTokens.space12)

            abActionButton("ab_loop_clear", isActive: false, isDisabled: abLoop.draft.aPoint == nil) {
                abLoop.clear()
                player.clearTimeABLoop()
            }

            Spacer(minLength: DesignTokens.space12)

            Button {
                let next = !abLoop.isEnabled
                abLoop.setEnabled(next)
                player.setTimeABLoopEnabled(next)
            } label: {
                // 循环符号用共享的 `repeat`：开启态只靠强调色表达（与睡眠/跟唱图标同款口径）；
                // `repeat.1` 是「播放顺序四态」唯一入口的独占字面量（PlaybackOrderIconContract 禁止复用）。
                Image(systemName: "repeat")
                    .font(.system(size: DesignTokens.font14))
                    .foregroundColor(abLoop.isEnabled ? appAccentColor : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(abLoop.interval == nil)
            .help("ab_loop_toggle_help".localized)
        }
        // B 点被卡在「禁用」时给一次轻提示：A 点已落但播放位置还没越过 A
        .onChange(of: abLoop.draft.aPoint) { _, newA in
            guard newA != nil, !abLoop.canMarkB(at: player.playbackTime) else { return }
            showHint("ab_loop_invalid_b_hint".localized)
        }
    }

    private func abActionButton(
        _ titleKey: String,
        isActive: Bool,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(titleKey.localized)
                .font(.caption)
                .foregroundColor(isActive ? appAccentColor : .primary)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
    }

    /// 设 B：把当前播放位置作为 B 点，交给引擎建立完整区间。
    private func applyMarkB() {
        guard abLoop.markB(player.playbackTime) else {
            showHint("ab_loop_invalid_b_hint".localized)
            return
        }
        guard let interval = abLoop.interval else {
            showHint("ab_loop_invalid_b_hint".localized)
            return
        }
        let applied = player.setTimeABLoop(start: interval.start, end: interval.end)
        guard applied else {
            // 引擎拒绝（区间非法 / 轨道不可用）：撤回草稿，避免界面显示一个不生效的区间
            abLoop.clear()
            showHint("ab_loop_invalid_b_hint".localized)
            return
        }
        // 新区间沿用用户当前的循环开关状态（关着就保持关，不偷偷打开）
        player.setTimeABLoopEnabled(abLoop.isEnabled)
    }

    private func showHint(_ text: String) {
        hintTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { abHint = text }
        hintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.hintDurationNanos)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { abHint = nil }
        }
    }
}

// MARK: - 收起态复用控件

/// transport 行右侧常驻的展开 / 收起箭头。
struct MacToolbarChevron: View {
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.system(size: DesignTokens.font13, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help((isExpanded ? "player_toolbar_collapse" : "player_toolbar_expand").localized)
        .accessibilityLabel((isExpanded ? "player_toolbar_collapse" : "player_toolbar_expand").localized)
    }
}

/// 收起态 A-B 运行徽标（循环开着就必须让用户知道，否则会以为播放器卡住）。
struct MacABLoopBadge: View {
    var body: some View {
        Text("ab_loop_badge")
            .font(.system(size: DesignTokens.font9, weight: .bold))
            .foregroundColor(.orange)
            .padding(.horizontal, DesignTokens.space4)
            .padding(.vertical, DesignTokens.space2)
            .background(
                Capsule().fill(Color.orange.opacity(0.15))
            )
            .accessibilityLabel("ab_loop_badge_help".localized)
    }
}

/// 收藏按钮（toolbar 与收起态共用）。
struct MacFavoriteToolbarButton: View {
    let isFavorite: Bool
    let isDisabled: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: DesignTokens.font16))
        }
        .buttonStyle(.plain)
        .foregroundColor(isFavorite ? .pink : .secondary)
        .disabled(isDisabled)
        .help((isFavorite ? "remove_from_liked_songs" : "add_to_liked_songs").localized)
    }
}

/// 队列按钮（toolbar 与收起态共用）。
struct MacQueueToolbarButton: View {
    let isDisabled: Bool
    let onShow: () -> Void

    var body: some View {
        Button(action: onShow) {
            Image(systemName: "list.number")
                .font(.system(size: DesignTokens.font16))
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .disabled(isDisabled)
        .help("playing_queue".localized)
    }
}

// MARK: - 设置 → 运行时配置

extension MacPlayerToolbarSettings {
    /// DeleteSettings 是 Codable blob（UserDefaults["DeleteSettings"]），设置页保存后
    /// 通过 .tingfiSettingsDidChange 通知回灌；这里只做字段同名映射，不加判定。
    init(settings: DeleteSettings) {
        self.init(
            showABLoopControls: settings.showABLoopControls,
            pinFavoriteWhenCollapsed: settings.pinFavoriteWhenCollapsed,
            pinQueueWhenCollapsed: settings.pinQueueWhenCollapsed,
            pinVolumeWhenCollapsed: settings.pinVolumeWhenCollapsed
        )
    }
}
