//
//  PlayerControlComponents.swift
//  TingFi
//
// target: ios-only（播放页控制区展示层：真机 CollapsiblePlayerControls 与帮助页演示共用）
//
//  2026-12-11 从 CollapsiblePlayerControls / PlayerProgressViews 抽出「长什么样」：
//  进度条 + 时间行、三键行（56/72/56）、展开工具行（顺序/队列/隔空播放/删除）。
//  真机侧保留 PlayerEngine 取数与动作；演示侧（GuideDemoPlayer 的 393×852 画布）直接调同一份。
//
//  交互分流：进度条的拖动 / seek 只在真机给 onSeek 时启用；演示不给闭包 → 只渲染静态条。
//  尺寸全部真机 pt，见 PlayerChromeLayout（同目录 PlayerContentComponents.swift）。
//

import SwiftUI

// MARK: - 进度条 + 时间行

/// 进度条与时间行：真机与演示共用同一版式。
/// 真机传 onSeek（可拖动 + 回传实测 frame）；演示不传 → 静态条，不接管手势。
struct PlayerProgressContent: View {
    /// 0…1 已播比例（调用方负责夹紧与非有限值兜底）
    let progress: Double
    let elapsed: TimeInterval
    let duration: TimeInterval
    /// 拖动 seek（真机传；演示 nil）
    var onSeek: ((Double) -> Void)?
    /// 竖向拖动收尾（真机透传给整页手势；演示 nil）
    var onVerticalDragEnd: ((CGFloat, CGFloat) -> Void)?
    /// 进度条实测 frame 回传（真机整页手势靠它让位；演示 nil）
    var onBarFrameChange: ((CGRect) -> Void)?
    /// App 强调色（读环境值；根注入见 ContentView / 演示画布根）
    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        VStack(spacing: PlayerChromeLayout.controlStackSpacing) {
            bar
            PlayerProgressTimes(elapsed: elapsed, duration: duration)
        }
        .padding(.horizontal, DesignTokens.space8)
    }

    @ViewBuilder private var bar: some View {
        if let onSeek {
            InteractiveProgressBar(
                progress: progress,
                onSeek: onSeek,
                onVerticalDragEnd: onVerticalDragEnd ?? { _, _ in }
            )
            .frame(height: PlayerChromeLayout.progressBarHeight)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(PlayerPageCoordinateSpace.name))
            } action: { frame in
                onBarFrameChange?(frame)
            }
        } else {
            PlayerProgressTrack(fraction: progress, accentColor: accentColor)
                .frame(height: PlayerChromeLayout.progressBarHeight)
        }
    }
}

/// 进度条本体（纯视觉）：灰底轨 + 主题色已播条 + 圆形把手。
/// 真机的拖动版把它包在 GeometryReader + DragGesture 里（InteractiveProgressBar）。
struct PlayerProgressTrack: View {
    /// 0…1 已播比例
    let fraction: Double
    let accentColor: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: DesignTokens.radius2)
                    .fill(Color.gray.opacity(0.3))
                    .frame(height: PlayerChromeLayout.progressTrackHeight)

                RoundedRectangle(cornerRadius: DesignTokens.radius2)
                    .fill(accentColor)
                    .frame(
                        width: geometry.size.width * fraction,
                        height: PlayerChromeLayout.progressTrackHeight
                    )

                Circle()
                    .fill(accentColor)
                    .frame(width: PlayerChromeLayout.progressThumb, height: PlayerChromeLayout.progressThumb)
                    .offset(
                        x: geometry.size.width * fraction - PlayerChromeLayout.progressThumb / 2
                    )
            }
        }
    }
}

/// 时间行：已播时间 ↔ 总时长（两端贴边）
struct PlayerProgressTimes: View {
    let elapsed: TimeInterval
    let duration: TimeInterval

    var body: some View {
        HStack {
            Text(Self.format(elapsed))
                .font(.caption)
                .foregroundColor(.secondary)

            Spacer()

            Text(Self.format(duration))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// 秒 → m:ss（非有限值按 0 显示）
    static func format(_ time: TimeInterval) -> String {
        let safeTime = time.isFinite ? max(0, time) : 0
        let minutes = Int(safeTime) / 60
        let seconds = Int(safeTime) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - 三键行

/// 常驻三键行：上一首 / 播放暂停 / 下一首，Spacer 均分、透明底、与进度条同宽。
/// 真机传 PlayerEngine 动作；演示传空实现（画布不接收点按）。
struct PlayerTransportRow: View {
    let isPlaying: Bool
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.space0) {
            Button(action: onPrevious) {
                Image(systemName: "backward.fill")
                    .font(PlayerChromeLayout.transportFont)
                    .frame(width: PlayerChromeLayout.transportSide, height: PlayerChromeLayout.transportSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Spacer()

            Button(action: onPlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(PlayerChromeLayout.playFont)
                    .frame(width: PlayerChromeLayout.playSide, height: PlayerChromeLayout.playSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Spacer()

            Button(action: onNext) {
                Image(systemName: "forward.fill")
                    .font(PlayerChromeLayout.transportFont)
                    .frame(width: PlayerChromeLayout.transportSide, height: PlayerChromeLayout.transportSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, DesignTokens.space8)
        .padding(.vertical, DesignTokens.space8)
    }
}

// MARK: - 展开工具行

/// 展开面板的四键行：播放顺序 / 队列 / 隔空播放 / 删除。
/// 透明容器、Spacer 均分、与进度条同宽（真机 mainToolRow 的版式）。
/// `pressedIndex` 只给演示做按下反馈；真机传 nil（系统按钮自带高亮）。
struct PlayerToolRow: View {
    let orderMode: PlaybackOrderMode
    /// 有当前曲目才允许删除（真机按 currentTrack 传）
    var hasTrack = true
    /// 演示按下反馈（0 顺序 / 1 队列 / 2 隔空播放 / 3 删除）
    var pressedIndex: Int?
    let onOrder: () -> Void
    let onQueue: () -> Void
    let onAirPlay: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.space0) {
            PlayerOrderButtonContent(
                mode: orderMode,
                pressed: pressedIndex == 0,
                action: onOrder
            )

            Spacer()

            toolButton(index: 1, icon: "list.bullet", action: onQueue)

            Spacer()

            toolButton(index: 2, icon: "airplayaudio", action: onAirPlay)

            Spacer()

            toolButton(
                index: 3,
                icon: "trash",
                action: onDelete,
                disabled: !hasTrack,
                label: Localized.deleteFile
            )
        }
        .padding(.horizontal, DesignTokens.space8)
        .padding(.vertical, DesignTokens.space8)
    }

    @ViewBuilder private func toolButton(
        index: Int,
        icon: String,
        action: @escaping () -> Void,
        disabled: Bool = false,
        label: String? = nil
    ) -> some View {
        let button = Button(action: action) {
            Image(systemName: icon)
                .font(PlayerChromeLayout.toolFont)
                .foregroundColor(.primary)
                .frame(width: PlayerChromeLayout.toolSide, height: PlayerChromeLayout.toolSide)
                .contentShape(Rectangle())
                .opacity(pressedIndex == index ? 0.5 : 1)
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(disabled)

        // 只有删除键有显式 a11y 文案（与真机一致；其余键沿用图标自带标签）
        if let label {
            button.accessibilityLabel(label)
        } else {
            button
        }
    }
}

/// 播放顺序四态轮换键：图标走 PlaybackOrderMode.systemImageName，
/// 非默认态着色与 a11y 文案走 PlayerControlCopy.playOrder（唯一判定）。
struct PlayerOrderButtonContent: View {
    let mode: PlaybackOrderMode
    var pressed = false
    let action: () -> Void
    /// App 强调色（读环境值；根注入见 ContentView / 演示画布根）
    @Environment(\.appAccentColor) private var accentColor

    private var plan: PlayerControlCopy.PlayOrder {
        PlayerControlCopy.playOrder(mode)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: mode.systemImageName)
                .font(.title3)
                .foregroundColor(plan.isActive ? accentColor : .primary)
                .frame(width: PlayerChromeLayout.toolSide, height: PlayerChromeLayout.toolSide)
                .contentShape(Rectangle())
                .opacity(pressed ? 0.5 : 1)
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(plan.accessibilityKey.localized)
    }
}
