import SwiftUI

struct EqualizerBarsExact: View {
    let color: Color
    let isActive: Bool
    let isLarge: Bool
    let trackId: String?

    private var minH: CGFloat { isLarge ? 2 : 1 }
    private var targetH: [CGFloat] { isLarge ? [4, 12, 8, 16] : [3, 8, 6, 10] }
    private let durations: [Double] = [0.6, 0.8, 0.4, 0.7]

    @State private var kick = false
    @Environment(\.scenePhase) private var scenePhase

    private var restartKey: String { "\(isActive)-\(trackId ?? "")" }

    var body: some View {
        HStack(alignment: .bottom, spacing: DesignTokens.space2) {
            ForEach(0 ..< 4, id: \.self) { i in
                RoundedRectangle(cornerRadius: DesignTokens.radius0)
                    .fill(color)
                    .frame(width: isLarge ? 2 : 1.5)
                    .frame(height: isActive && kick ? targetH[i] : minH)
                    .animation(
                        isActive
                            ? .easeInOut(duration: durations[i]).repeatForever(autoreverses: true)
                            : .easeInOut(duration: 0.2),
                        value: kick
                    )
            }
        }
        .frame(width: isLarge ? 12 : 10, height: isLarge ? 20 : 12)
        .id(restartKey)                 // force view identity reset on key change
        .task(id: restartKey) { restart() } // runs on mount and when key changes
        .onChange(of: scenePhase) { _, p in
            if p == .active { restart() }   // recover after app foregrounding
        }
    }

    private func restart() {
        kick = false
        DispatchQueue.main.async {
            if isActive { kick = true }     // start a fresh repeatForever cycle
        }
    }
}

// hex→Color 解析已收口到 Models/AppearanceTheme.swift 的 `Color(hex:)`（全仓唯一实现，2026-09-15 M3）

/// Owns the fast-changing progress observation so the complete PlayerView
/// (artwork, sheets and controls) is not recomputed four times per second.
struct PlayerProgressSection: View {
    @Environment(PlayerEngine.self) private var playerEngine
    let duration: TimeInterval
    /// 进度条实测 frame 回传（整页坐标系）：整页手势靠它把「起手在进度条上」的横/纵手势让给 seek
    /// （旧实现写死控制容器顶部 60pt，过宽，见 `PlayerView+PageGestures` / 复核 ②）
    let onProgressBarFrameChange: (CGRect) -> Void
    let onSeek: (TimeInterval) -> Void
    /// 进度条竖向收尾回传（translationHeight, predictedHeight）。
    /// 整页手势在进度条上收不到事件，竖向动作由进度条入口转交给整页手势的同一收尾实现。
    let onVerticalDragEnd: (CGFloat, CGFloat) -> Void

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        let value = playerEngine.progress.playbackTime / duration
        guard value.isFinite else { return 0 }
        return max(0, min(1, value))
    }

    /// 版式在 PlayerProgressContent（真机与帮助页演示共用）；这里只把引擎读数换成参数。
    var body: some View {
        PlayerProgressContent(
            progress: fraction,
            elapsed: playerEngine.progress.playbackTime,
            duration: duration,
            onSeek: { onSeek($0 * duration) },
            onVerticalDragEnd: onVerticalDragEnd,
            onBarFrameChange: onProgressBarFrameChange
        )
    }
}

struct InteractiveProgressBar: View {
    let progress: Double
    let onSeek: (Double) -> Void
    /// 竖向拖动收尾（translationHeight, predictedHeight），由整页手势的同一实现处理。
    /// 为什么进度条自己处理竖向：它在最上层拿到触摸，整页手势收不到；若把整页手势改成
    /// 同时接管这里，会出现两份互相打架的方向/阈值逻辑。这里只做「方向锁定 + 转交」。
    let onVerticalDragEnd: (CGFloat, CGFloat) -> Void
    /// App 强调色（读环境值；根注入见 ContentView）
    @Environment(\.appAccentColor) private var accentColor

    @State private var isDragging = false
    @State private var dragProgress: Double = 0
    /// 起手方向锁定：首帧位移不足阈值前不判定，避免斜向/抖动误 seek。
    @State private var lockedAxis: PlayerPageGesture.Axis?

    var displayProgress: Double {
        isDragging ? dragProgress : progress
    }

    var body: some View {
        GeometryReader { geometry in
            // 条本体在 PlayerProgressTrack（真机与演示共用）；这里只加拖动判定
            PlayerProgressTrack(fraction: displayProgress, accentColor: accentColor)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if lockedAxis == nil {
                                guard let axis = PlayerPageGesture.lockedAxis(translation: value.translation) else {
                                    return
                                }
                                lockedAxis = axis
                            }
                            // 竖向交给整页手势收尾（展开 / 收起 / 缩回），进度条不消费
                            guard lockedAxis == .horizontal else { return }
                            isDragging = true
                            dragProgress = max(0, min(1, value.location.x / geometry.size.width))
                        }
                        .onEnded { value in
                            let axis = lockedAxis
                            lockedAxis = nil
                            let finalProgress = max(0, min(1, value.location.x / geometry.size.width))

                            switch axis {
                            case .horizontal:
                                onSeek(finalProgress)
                                isDragging = false
                            case .vertical:
                                isDragging = false
                                onVerticalDragEnd(
                                    value.translation.height,
                                    value.predictedEndTranslation.height
                                )
                            case .none:
                                // 位移未达锁定阈值 = 点击：仍按按下点跳转（保留原点击行为）
                                onSeek(finalProgress)
                            }
                        }
                )
        }
    }
}
