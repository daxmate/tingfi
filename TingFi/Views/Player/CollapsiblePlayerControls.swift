import SwiftUI

/// 播放页折叠控制容器：常驻进度条 + 三键（上一首/播放暂停/下一首），
/// 上滑展开更多按钮：主工具行（播放顺序/歌单/输出源/删除）+ 辅助行（定时），下滑收起。
/// 三键行与展开工具行均为透明容器：按钮用 Spacer 均匀分布、与进度条同宽。
///
/// 2026-09-22：展开/收起手势改由**整页手势**驱动（展开状态提升为 `isExpanded` Binding，
/// 见 `PlayerView+PageGestures`）——容器内原来那份 DragGesture 已删，避免两套阈值打架；
/// 展开区的「歌词」按钮同时取消（左滑整页任意位置即开全屏歌词）。
///
/// 2026-10-12：删掉底部切换箭头（展开/收起已由整页手势驱动，箭头冗余）；
/// 「删除当前歌曲」按钮并入主工具行（播放顺序/歌单/输出源/删除 四项均分），二次确认后走 `TrackDeletionService` 唯一入口。
struct CollapsiblePlayerControls: View {
    @Environment(PlayerEngine.self) private var playerEngine
    /// 动作结果反馈（唯一入口见 Views/Shared/ActionFeedback.swift）
    @Environment(ActionFeedbackCenter.self) private var actionFeedback
    /// 展开状态由 PlayerView 持有（整页手势要读写）：上滑展开 / 下滑先收起 / 封面让位
    @Binding var isExpanded: Bool
    /// 删除当前歌曲的二次确认弹窗
    @State private var showDeleteConfirmation = false

    let duration: TimeInterval
    /// App 强调色（读环境值；根注入见 ContentView）
    @Environment(\.appAccentColor) private var accentColor
    let onSeek: (TimeInterval) -> Void
    let showSleepTimerButton: Bool
    let sleepTimerEndDate: Date?
    let sleepTimerIsEndOfTrack: Bool
    let sleepTimerRemainingMinutes: Int?
    let onStartSleepTimer: (Int) -> Void
    let onStartSleepTimerEndOfTrack: () -> Void
    let onCancelSleepTimer: () -> Void

    /// 是否任一睡眠定时激活（倒计时 / 播完当前曲停）；UI 图标与菜单共用。
    private var sleepTimerActive: Bool {
        sleepTimerEndDate != nil || sleepTimerIsEndOfTrack
    }
    let onShowQueue: () -> Void
    let onShowAirPlay: () -> Void
    /// 进度条实测 frame 回传（整页坐标系）：整页手势据此把起手在进度条上的手势让给 seek
    let onProgressBarFrameChange: (CGRect) -> Void
    /// 进度条起手的竖向拖动收尾（整页手势在进度条上收不到事件）：透传给整页同一收尾实现
    let onProgressBarVerticalDrag: (CGFloat, CGFloat) -> Void

    var body: some View {
        VStack(spacing: PlayerChromeLayout.controlStackSpacing) {
            PlayerProgressSection(
                duration: duration,
                onProgressBarFrameChange: onProgressBarFrameChange,
                onSeek: onSeek,
                onVerticalDragEnd: onProgressBarVerticalDrag
            )

            // 版式在 PlayerTransportRow（真机与帮助页演示共用）；这里只接引擎动作。
            PlayerTransportRow(
                isPlaying: playerEngine.isPlaying,
                onPrevious: {
                    Task {
                        await playerEngine.previousTrack()
                    }
                },
                onPlayPause: {
                    if playerEngine.isPlaying {
                        playerEngine.pause()
                    } else {
                        playerEngine.play()
                    }
                },
                onNext: {
                    Task {
                        await playerEngine.nextTrack()
                    }
                }
            )

            if isExpanded {
                expandedSection
            }
        }
        .alert(Localized.deleteFile, isPresented: $showDeleteConfirmation) {
            Button(Localized.delete, role: .destructive) { deleteCurrentTrack() }
            Button(Localized.cancel, role: .cancel) {}
        } message: {
            if let track = playerEngine.currentTrack {
                Text(Localized.deleteFileConfirmation(track.displayTitle))
            }
        }
    }

    // MARK: - 展开区

    private var expandedSection: some View {
        VStack(spacing: DesignTokens.space12) {
            // 版式在 PlayerToolRow（真机与帮助页演示共用）；动作仍是原来的引擎 / sheet 入口。
            PlayerToolRow(
                orderMode: playerEngine.playbackOrderMode,
                hasTrack: playerEngine.currentTrack != nil,
                pressedIndex: nil,
                onOrder: {
                    playerEngine.cyclePlaybackOrderMode()
                },
                onQueue: {
                    onShowQueue()
                },
                onAirPlay: {
                    onShowAirPlay()
                },
                onDelete: {
                    guard playerEngine.currentTrack != nil else { return }
                    showDeleteConfirmation = true
                }
            )
            accessoryRow
        }
        .padding(.top, DesignTokens.space2)
    }

    /// 辅助行：定时（可开关，靠左；歌词按钮已于 2026-09-22 取消）。
    /// 仅当定时按钮开启才渲染；删除按钮已并入主工具行（2026-10-12）。
    @ViewBuilder private var accessoryRow: some View {
        if showSleepTimerButton {
            HStack(spacing: DesignTokens.space0) {
                sleepTimerButton
                Spacer()
            }
            .padding(.horizontal, DesignTokens.space8)
            .padding(.vertical, DesignTokens.space8)
        }
    }

    /// 睡眠定时菜单当前状态（剩余分钟 / 本曲结束 / 无）。
    private var sleepTimerPlan: PlayerControlCopy.SleepTimer {
        PlayerControlCopy.sleepTimer(
            active: sleepTimerActive,
            remainingMinutes: sleepTimerRemainingMinutes,
            isEndOfTrack: sleepTimerIsEndOfTrack
        )
    }

    private var sleepTimerButton: some View {
        Menu {
            Button(Localized.sleepTimer15Minutes) {
                onStartSleepTimer(15)
            }
            Button(Localized.sleepTimer30Minutes) {
                onStartSleepTimer(30)
            }
            Button(Localized.sleepTimer45Minutes) {
                onStartSleepTimer(45)
            }
            Button(Localized.sleepTimer60Minutes) {
                onStartSleepTimer(60)
            }
            // 新睡眠定时键直取 .localized：LocalizationHelper 已到结构预算上限（599/600 行）。
            Button("sleep_timer_90_minutes".localized) {
                onStartSleepTimer(90)
            }

            Divider()

            Button("sleep_timer_end_of_track".localized) {
                onStartSleepTimerEndOfTrack()
            }

            if sleepTimerActive {
                Divider()

                if let key = sleepTimerPlan.statusKey {
                    if let minutes = sleepTimerPlan.minutes {
                        Text(key.localized(with: minutes))
                    } else {
                        Text(key.localized)
                    }
                }

                Button(Localized.cancelSleepTimer, role: .destructive) {
                    onCancelSleepTimer()
                }
            }
        } label: {
            Image(systemName: sleepTimerActive ? "timer.circle.fill" : "timer")
                .font(UIScreen.main.scale < UIScreen.main.nativeScale ? .title2 : .title)
                .foregroundColor(sleepTimerActive ? accentColor : .primary)
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(Localized.sleepTimer)
    }

    /// 确认后执行：删除仪式走唯一入口 `TrackDeletionService`；队列变更走引擎唯一入口，
    /// 视图不手写下标数学。
    /// - 队列 > 1：先把当前项移出 `currentIndex`（当前项不可直接移除）并自动接着播下一首，
    ///   再按 stableId 移除被删曲目。
    /// - 队列 == 1：当前项无论如何都不可移除 → 停止播放并清空队列。
    private func deleteCurrentTrack() {
        guard let track = playerEngine.currentTrack else { return }
        let stableId = track.stableId
        Task { @MainActor in
            if playerEngine.playbackQueue.count > 1 {
                await playerEngine.nextTrack()
                playerEngine.removeQueueItem(stableId: stableId)
            } else {
                playerEngine.stopAndClearQueue()
            }
            // 删除仪式（设置分支 / 删文件 / 删 DB 引用 / 通知刷新）见 TrackDeletionService
            let outcome = TrackDeletionService.delete(items: [TrackDeletionService.Item(track: track)])
            TrackDeletionFeedback.present(outcome, actionFeedback: actionFeedback)
        }
    }
}
