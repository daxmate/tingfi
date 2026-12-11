//
//  KaraokeBarContent.swift
//  TingFi
//
// target: 双端共享（iOS 真机跟唱条与帮助页演示共用；macOS 随 KaraokeControlBar 一起编译，
//  但不用它的命中几何 —— KaraokeBarLayout 在 macOS 只给保守估算）
//
//  2026-12-11 从 KaraokeControlBar 原样搬出「长什么样」：AB 等终点提示 / 对齐入口即时反馈 /
//  三键行（上一句 / 播放暂停 / 下一句）/ 四胶囊行（倍速 / 单句循环 / AB / 歌词对齐）。
//  真机壳保留 KaraokeController、PlayerEngine、对齐动作与环境读取，只把值传进来；
//  演示按快照传值，倍速菜单不传候选（speedOptions 为空 → 只画胶囊，菜单由演示自绘）。
//
//  几何：KaraokeBarLayout 统一定义按钮边长 / 间距 / 胶囊内边距，真机排版与演示命中表同源。
//

import SwiftUI
#if os(iOS)
    import UIKit
#endif

// MARK: - 实测几何上报（演示命中用）

/// 跟唱条上可点元素的槽位（与七动作一一对应）。
enum KaraokeBarSlot: Hashable {
    case prev, play, next, speed, loop, ab, align
}

/// 跟唱条实测几何报告：元素 frame 均在 `spaceName` 坐标空间内（控制条本地 pt）。
/// 真机不消费（`onFramesChange` 不传）；帮助页演示按实测命中，不再用字体估算。
struct KaraokeBarFrameReport: Equatable {
    /// 控制条根视图声明的坐标空间名；所有元素 frame 相对它
    static let spaceName = "tingfi.karaokeBarFrames"
    var frames: [KaraokeBarSlot: CGRect] = [:]
    var bar: CGRect?
}

private struct KaraokeBarFramesKey: PreferenceKey {
    static var defaultValue: [KaraokeBarSlot: CGRect] { [:] }

    static func reduce(
        value: inout [KaraokeBarSlot: CGRect],
        nextValue: () -> [KaraokeBarSlot: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct KaraokeBarBoundsKey: PreferenceKey {
    static var defaultValue: CGRect? { nil }

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}

/// 把某个可点元素在控制条坐标空间里的实测 frame 上报给根视图。
private struct KaraokeBarFrameReporter: ViewModifier {
    let slot: KaraokeBarSlot

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: KaraokeBarFramesKey.self,
                    value: [slot: proxy.frame(in: .named(KaraokeBarFrameReport.spaceName))]
                )
            }
        }
    }
}

private extension View {
    func reportingKaraokeFrame(_ slot: KaraokeBarSlot) -> some View {
        modifier(KaraokeBarFrameReporter(slot: slot))
    }
}

// MARK: - 跟唱条几何（真机 pt）

/// 真机排版常量与回退估算。**iOS 命中以实测 frame 为准**（`KaraokeBarFrameReport`）；
/// 这里的 `metrics` 只在 macOS / 演示首帧（布局尚未上报）时兜底，不再作为唯一口径。
@MainActor
enum KaraokeBarLayout {
    /// 上一句 / 下一句按钮
    static let smallButton: CGFloat = 42
    /// 播放暂停按钮
    static let playButton: CGFloat = 54
    /// 三键水平间距（按钮中心 ±(buttonSpacing/2 + play/2)）
    static let buttonSpacing: CGFloat = 24
    /// 胶囊之间的间距
    static let pillSpacing: CGFloat = DesignTokens.space10
    /// 行与行之间的间距（VStack spacing）
    static let stackSpacing: CGFloat = DesignTokens.space10
    /// 控制条内上下内边距（真机 .padding(.vertical, space6)）
    static let innerVerticalPadding: CGFloat = DesignTokens.space6
    /// 控制条距底部安全区的高度（真机 .padding(.bottom, space12)）
    static let barBottomPadding: CGFloat = DesignTokens.space12
    /// 胶囊左右内边距
    static let pillHorizontalPadding: CGFloat = DesignTokens.space16
    /// 胶囊最小宽度（歌词对齐键真机写死 44 最小可点面积）
    static let pillMinWidth: CGFloat = 44
    /// 胶囊高度（footnote 行高 ≈ 15.5 + 上下各 8）
    static let pillHeight: CGFloat = DesignTokens.space32

    /// 胶囊文字宽（与组件同一字体：footnote semibold）
    static func textPillWidth(_ text: String) -> CGFloat {
        #if os(iOS)
            let font = UIFont.preferredFont(forTextStyle: .footnote)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            return max(pillMinWidth, ceil(width) + pillHorizontalPadding * 2)
        #else
            // macOS 不展示这套命中几何（演示只在 iOS），按字符数保守估算
            return max(pillMinWidth, CGFloat(text.count) * footnoteApproxWidth + pillHorizontalPadding * 2)
        #endif
    }

    /// 胶囊图标宽（SF Symbol 在 footnote 字号下的实际宽度）
    static func iconPillWidth(_ systemName: String) -> CGFloat {
        #if os(iOS)
            let font = UIFont.preferredFont(forTextStyle: .footnote)
            let configuration = UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold)
            let width = UIImage(systemName: systemName, withConfiguration: configuration)?.size.width ?? font.pointSize
            return max(pillMinWidth, ceil(width) + pillHorizontalPadding * 2)
        #else
            return max(pillMinWidth, CGFloat(systemName.count) * footnoteApproxWidth + pillHorizontalPadding * 2)
        #endif
    }

    /// 非 iOS 平台估算用的单字宽（只在 macOS 编译面用到，不参与 iOS 命中）
    private static let footnoteApproxWidth: CGFloat = 8

    /// 胶囊行宽：倍速文字 / 单句循环图标 / AB 文字 / 对齐图标
    static func pillRowWidth(speed: Double, abLabel: String) -> CGFloat {
        let widths = pillWidths(speed: speed, abLabel: abLabel)
        return widths.reduce(0, +) + pillSpacing * CGFloat(widths.count - 1)
    }

    private static func pillWidths(speed: Double, abLabel: String) -> [CGFloat] {
        [
            textPillWidth(String(format: "%.1fx", speed)),
            iconPillWidth("repeat"),
            textPillWidth(abLabel),
            iconPillWidth("waveform.badge.magnifyingglass"),
        ]
    }

    /// 跟唱条各部件的命中矩形（真机 pt）。与 KaraokeBarContent 的 VStack / HStack 排版同源：
    /// 内容贴底（距 Home 指示条 barBottomPadding），三键行在下、胶囊行在上。
    static func metrics(
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        bottomInset: CGFloat,
        speed: Double,
        isWaitingABEnd: Bool
    ) -> KaraokeBarMetrics {
        let barBottom = containerHeight - bottomInset - barBottomPadding
        let bigRowBottom = barBottom - innerVerticalPadding
        let bigRowTop = bigRowBottom - playButton
        let centerY = (bigRowTop + bigRowBottom) / 2
        let pillBottom = bigRowTop - stackSpacing
        let pillTop = pillBottom - pillHeight
        let barTop = pillTop - innerVerticalPadding
        let bar = CGRect(
            x: 0,
            y: barTop,
            width: containerWidth,
            height: barBottom + innerVerticalPadding - barTop
        )

        let centerX = containerWidth / 2
        let sideCenter = buttonSpacing / 2 + playButton / 2
        let prev = CGRect(
            x: centerX - sideCenter - smallButton / 2,
            y: centerY - smallButton / 2,
            width: smallButton,
            height: smallButton
        )
        let play = CGRect(
            x: centerX - playButton / 2,
            y: centerY - playButton / 2,
            width: playButton,
            height: playButton
        )
        let next = CGRect(
            x: centerX + sideCenter - smallButton / 2,
            y: centerY - smallButton / 2,
            width: smallButton,
            height: smallButton
        )

        let abLabel = isWaitingABEnd ? "AB…" : "AB"
        let widths = pillWidths(speed: speed, abLabel: abLabel)
        var x = centerX - (widths.reduce(0, +) + pillSpacing * CGFloat(widths.count - 1)) / 2
        var pillRects: [CGRect] = []
        for width in widths {
            pillRects.append(CGRect(x: x, y: pillTop, width: width, height: pillHeight))
            x += width + pillSpacing
        }

        return KaraokeBarMetrics(
            bar: bar,
            prev: prev,
            play: play,
            next: next,
            speed: pillRects[0],
            loop: pillRects[1],
            ab: pillRects[2],
            align: pillRects[3]
        )
    }
}

/// 跟唱条命中几何（真机 pt）
struct KaraokeBarMetrics {
    let bar: CGRect
    let prev: CGRect
    let play: CGRect
    let next: CGRect
    let speed: CGRect
    let loop: CGRect
    let ab: CGRect
    let align: CGRect
}

// MARK: - 控制条内容

/// 跟唱控制条：三键行 + 四胶囊行。真机与演示共用；所有状态由调用方给，组件不做决策。
struct KaraokeBarContent: View {
    /// 是否在播放（决定播放 / 暂停图标）
    var playing: Bool
    /// 当前倍速
    var speed: Double
    /// 单句循环
    var isSingleLineLoop: Bool
    /// AB 区间（b == nil = 等选终点）
    var abLoop: ABLoopState?
    /// 对齐入口的即时反馈（真机传 controller.entryNotice；演示不传）
    var entryNotice: LyricAlignmentFeature.EntryNotice?
    /// 自定义提示文案（演示用；真机不传）
    var noticeText: String?
    /// 当前曲目是否已有对齐产物（决定图标）
    var hasAlignedLyrics: Bool
    /// 当前曲目能否对齐（决定灰显）
    var canAlign: Bool
    /// 倍速菜单候选（空 = 只画胶囊，菜单由调用方负责）
    var speedOptions: [Double] = []
    /// 画布内不接收点按，七动作由外壳按坐标判定
    var onPrevious: () -> Void = {}
    var onPlayPause: () -> Void = {}
    var onNext: () -> Void = {}
    var onSelectSpeed: (Double) -> Void = { _ in }
    var onToggleSingleLineLoop: () -> Void = {}
    var onToggleAB: () -> Void = {}
    var onAlign: () -> Void = {}
    /// 可点元素实测 frame 回调（帮助页演示传入；真机不传 = 零行为变化）
    var onFramesChange: ((KaraokeBarFrameReport) -> Void)?

    @Environment(\.appAccentColor) private var accentColor
    @State private var measuredSlotFrames: [KaraokeBarSlot: CGRect] = [:]
    @State private var measuredBarFrame: CGRect?

    /// 等选终点态：AB 已启用但 b 未设
    private var isWaitingABEnd: Bool {
        guard let ab = abLoop else { return false }
        return ab.b == nil
    }

    private var abLabel: String {
        isWaitingABEnd ? "AB…" : "AB"
    }

    var body: some View {
        // ⚠️ 提示 / 反馈行是**浮层**，不得回到下面的 VStack：它们是条件出现的，
        // 一旦参与排版会把整条控制条顶高约一行（≈32pt），而 KaraokeBarLayout.metrics
        // 按「没有提示行」算高度 —— 演示命中表会整体偏低、胶囊点不中（2026-12-11 真机反馈）。
        VStack(spacing: KaraokeBarLayout.stackSpacing) {
            // 播放控制三键：上一句 / 播放暂停 / 下一句（歌词行级，用户 2026-08-29 拍板）
            HStack(spacing: KaraokeBarLayout.buttonSpacing) {
                prevLineButton.reportingKaraokeFrame(.prev)
                playPauseButton.reportingKaraokeFrame(.play)
                nextLineButton.reportingKaraokeFrame(.next)
            }

            // 跟唱模式按钮：倍速 / 单句循环 / AB / 歌词对齐（第 4 键只放图标，避免窄机型挤出）
            HStack(spacing: KaraokeBarLayout.pillSpacing) {
                speedButton.reportingKaraokeFrame(.speed)
                singleLineLoopButton.reportingKaraokeFrame(.loop)
                abButton.reportingKaraokeFrame(.ab)
                lyricAlignmentButton.reportingKaraokeFrame(.align)
            }
        }
        .padding(.vertical, KaraokeBarLayout.innerVerticalPadding)
        .overlay(alignment: .top) {
            hintLayer
                // 浮层底边贴住控制条上沿：提示向上生长，控制条高度恒定
                .alignmentGuide(.top) { $0[.bottom] }
        }
        .coordinateSpace(name: KaraokeBarFrameReport.spaceName)
        .background { barBoundsReader }
        .onPreferenceChange(KaraokeBarFramesKey.self) { frames in
            guard onFramesChange != nil else { return }
            measuredSlotFrames = frames
            publishFrames()
        }
        .onPreferenceChange(KaraokeBarBoundsKey.self) { frame in
            guard onFramesChange != nil else { return }
            measuredBarFrame = frame
            publishFrames()
        }
        .animation(.easeInOut(duration: 0.2), value: entryNotice)
    }

    // MARK: - 实测几何

    /// 控制条根视图在自身坐标空间里的 bounds（origin 即元素 frame 的原点）
    private var barBoundsReader: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: KaraokeBarBoundsKey.self,
                value: proxy.frame(in: .named(KaraokeBarFrameReport.spaceName))
            )
        }
    }

    private func publishFrames() {
        guard let onFramesChange else { return }
        onFramesChange(
            KaraokeBarFrameReport(frames: measuredSlotFrames, bar: measuredBarFrame)
        )
    }

    /// AB 等终点提示 + 对齐入口即时反馈（浮层，不参与控制条排版）
    @ViewBuilder private var hintLayer: some View {
        VStack(spacing: KaraokeBarLayout.stackSpacing) {
            if isWaitingABEnd {
                Text("karaoke_ab_end_hint".localized)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(accentColor)
                    .padding(.horizontal, DesignTokens.space12)
                    .padding(.vertical, DesignTokens.space4)
                    .background(Capsule().fill(.ultraThinMaterial))
            }
            // 对齐入口的即时反馈（与播放页同一份 controller 状态）：短暂显示，不打断跟唱
            if let notice = entryNotice {
                noticeRow {
                    if notice == .preparing {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .scaleEffect(0.6)
                    }
                } content: {
                    Text(notice.message)
                }
            } else if let noticeText {
                noticeRow {
                    EmptyView()
                } content: {
                    Text(noticeText)
                }
            }
        }
    }

    private func noticeRow<Leading: View, Content: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: DesignTokens.space6) {
            leading()
            content()
        }
        .font(.caption2.weight(.medium))
        .foregroundColor(.secondary)
        .padding(.horizontal, DesignTokens.space12)
        .padding(.vertical, DesignTokens.space4)
        .background(Capsule().fill(.ultraThinMaterial))
        .transition(.opacity)
    }

    // MARK: - 播放控制（上一句 / 播放暂停 / 下一句）

    private var prevLineButton: some View {
        Button(action: onPrevious) {
            Image(systemName: "chevron.up")
                .font(.system(size: DesignTokens.font17, weight: .semibold))
                .foregroundColor(.primary.opacity(0.85))
                .frame(width: KaraokeBarLayout.smallButton, height: KaraokeBarLayout.smallButton)
                .background(Circle().fill(.ultraThinMaterial))
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("karaoke_previous_line".localized)
    }

    private var playPauseButton: some View {
        Button(action: onPlayPause) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: DesignTokens.font22, weight: .semibold))
                .foregroundColor(accentColor)
                .frame(width: KaraokeBarLayout.playButton, height: KaraokeBarLayout.playButton)
                .background(Circle().fill(.ultraThinMaterial))
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(playing ? "karaoke_pause".localized : "karaoke_play".localized)
    }

    private var nextLineButton: some View {
        Button(action: onNext) {
            Image(systemName: "chevron.down")
                .font(.system(size: DesignTokens.font17, weight: .semibold))
                .foregroundColor(.primary.opacity(0.85))
                .frame(width: KaraokeBarLayout.smallButton, height: KaraokeBarLayout.smallButton)
                .background(Circle().fill(.ultraThinMaterial))
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("karaoke_next_line".localized)
    }

    // MARK: - 倍速

    /// 倍速：点击弹出速度菜单（除当前档位外的其他速度点选，用户 2026-08-29 拍板）
    @ViewBuilder private var speedButton: some View {
        if speedOptions.isEmpty {
            speedPill
        } else {
            Menu {
                ForEach(speedOptions, id: \.self) { level in
                    Button {
                        onSelectSpeed(level)
                    } label: {
                        Text(String(format: "%.1fx", level))
                    }
                }
            } label: {
                speedPill
            }
            .accessibilityLabel(String(format: "karaoke_speed_label".localized, speed))
        }
    }

    private var speedPill: some View {
        pill(isHighlighted: speed != 1.0) {
            Text(String(format: "%.1fx", speed))
        }
    }

    // MARK: - 单句循环

    private var singleLineLoopButton: some View {
        Button(action: onToggleSingleLineLoop) {
            pill(isHighlighted: isSingleLineLoop) {
                Image(systemName: "repeat")
            }
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("karaoke_single_line_loop".localized)
    }

    // MARK: - AB 循环

    /// AB 按钮：单击切换（用户 2026-08-29 拍板：不用长按）。
    /// 未启用 → 以当前句为 A 进入等选终点；已启用 → 退出 AB 循环。
    private var abButton: some View {
        Button(action: onToggleAB) {
            pill(isHighlighted: abLoop != nil) {
                Text(abLabel)
            }
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("karaoke_ab_loop".localized)
        .accessibilityHint("karaoke_ab_loop_hint".localized)
    }

    // MARK: - 歌词对齐

    /// 歌词时间轴对齐（第 4 个模式按钮）：可用性判据与播放页共用 LyricAlignmentActions，不另拼一套。
    /// 窄机型只放图标 + 44pt 最小可点面积，避免 4 个胶囊把一行挤出/截断。
    private var lyricAlignmentButton: some View {
        Button(action: onAlign) {
            pill(isHighlighted: false, isDimmed: !canAlign) {
                Image(systemName: hasAlignedLyrics ? "waveform.badge.checkmark" : "waveform.badge.magnifyingglass")
            }
        }
        .buttonStyle(PlainButtonStyle())
        .frame(minWidth: KaraokeBarLayout.pillMinWidth, minHeight: KaraokeBarLayout.pillMinWidth)
        .accessibilityLabel("lyrics.align.action".localized)
    }

    // MARK: - 胶囊样式

    private func pill<Content: View>(
        isHighlighted: Bool,
        isDimmed: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .font(.footnote.weight(.semibold))
            .foregroundColor(isHighlighted ? accentColor : (isDimmed ? Color.secondary : Color.primary.opacity(0.85)))
            .padding(.horizontal, KaraokeBarLayout.pillHorizontalPadding)
            .padding(.vertical, DesignTokens.space8)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().fill(isHighlighted ? accentColor.opacity(0.16) : Color.clear))
            .overlay(
                Capsule().stroke(
                    isHighlighted ? accentColor.opacity(0.7) : Color.primary.opacity(0.1),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
    }
}

// MARK: - Preview

#Preview {
    KaraokeBarContent(
        playing: true,
        speed: 0.8,
        isSingleLineLoop: true,
        abLoop: ABLoopState(a: 1, b: nil),
        entryNotice: nil,
        hasAlignedLyrics: true,
        canAlign: true,
        speedOptions: [0.5, 0.6, 0.7, 0.9]
    )
    .environment(\.appAccentColor, .blue)
    .padding()
}
