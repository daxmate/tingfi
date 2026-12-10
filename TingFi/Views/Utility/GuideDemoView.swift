//
//  GuideDemoView.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 手势演示；Mac 设置页不含帮助目录）
//
//  帮助详情页的手势演示卡：3.5 秒一循环，用 TimelineView(.animation) 按时间算相位——
//  **不用** repeatForever 常驻动画，页面不可见时随 TimelineView 自然停。
//  Reduce Motion 为真时不跑时间轴，改为并排 3 帧静态分镜（同一套几何 + 固定相位）。
//  全部用 Shape / Text / Image(systemName:) 绘制，不新增图片资源；
//  也不驱动 PlayerEngine / KaraokeController（演示与真实播放无耦合）。
//

import SwiftUI

struct GuideDemoView: View {
    let kind: GuideDemoKind
    let accentColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    private static let loopDuration: TimeInterval = 3.5
    private static let storyboardPhases: [Double] = [0.15, 0.5, 0.85]

    var body: some View {
        Group {
            if reduceMotion {
                if case .none = kind {
                    // 没有手势可演示的条目：分镜没有意义，只给静态说明
                    GuideDemoFrame(kind: kind, phase: 0.5, accentColor: accentColor)
                } else {
                    storyboard
                }
            } else {
                TimelineView(.animation) { context in
                    GuideDemoFrame(kind: kind, phase: phase(at: context.date), accentColor: accentColor)
                }
            }
        }
        .padding(DesignTokens.space12)
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: DesignTokens.radius16))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        // 演示是装饰性辅助：语义由详情文案承担，VoiceOver 不逐帧朗读
        .accessibilityHidden(true)
    }

    /// Reduce Motion：三帧静态分镜 + 方向箭头（同一套几何按固定相位绘制）
    private var storyboard: some View {
        HStack(spacing: DesignTokens.space4) {
            ForEach(Array(Self.storyboardPhases.enumerated()), id: \.offset) { item in
                GuideDemoFrame(kind: kind, phase: item.element, accentColor: accentColor)
                if item.offset < Self.storyboardPhases.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: DesignTokens.font12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
        }
    }

    /// 时间 → 循环相位（0..<1）；用取余而非累加，切后台回来不会漂移
    private func phase(at date: Date) -> Double {
        let elapsed = date.timeIntervalSince(startedAt)
        guard elapsed > 0 else { return 0 }
        return elapsed.truncatingRemainder(dividingBy: Self.loopDuration) / Self.loopDuration
    }
}

// MARK: - 单帧几何

private struct GuideDemoFrame: View {
    let kind: GuideDemoKind
    let phase: Double
    let accentColor: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                switch kind {
                case .artworkSwipe:
                    artworkSwipe(size: proxy.size)
                case .pullClose:
                    pullClose(size: proxy.size)
                case .expandControls:
                    expandControls(size: proxy.size)
                case .openFullLyrics:
                    openFullLyrics(size: proxy.size)
                case .searchLyrics:
                    searchLyrics(size: proxy.size)
                case .karaoke:
                    karaoke(size: proxy.size)
                case .none:
                    staticNote
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    /// 左右滑封面切歌：封面往返平移，两侧箭头按方向点亮
    private func artworkSwipe(size: CGSize) -> some View {
        let travel = CGFloat(sin(phase * 2 * .pi))
        let cardWidth = size.width * 0.46
        let cardHeight = size.height * 0.68
        return ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(Color.white.opacity(0.06))
                .frame(width: cardWidth + 18, height: cardHeight + 18)

            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(
                    LinearGradient(
                        colors: [accentColor.opacity(0.9), accentColor.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: cardWidth, height: cardHeight)
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: DesignTokens.font22, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                )
                .offset(x: travel * size.width * 0.17)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 8)

            HStack {
                Image(systemName: "chevron.left")
                    .opacity(Double(0.2 + 0.8 * max(0, -travel)))
                Spacer()
                Image(systemName: "chevron.right")
                    .opacity(Double(0.2 + 0.8 * max(0, travel)))
            }
            .font(.system(size: DesignTokens.font18, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, DesignTokens.space8)
        }
    }

    /// 下拉收起播放页：卡片整体下移缩小淡出，顶部下箭头提示方向
    private func pullClose(size: CGSize) -> some View {
        let pull = CGFloat(ease(ramp(phase, 0.1, 0.68)))
        let gone = CGFloat(ramp(phase, 0.62, 0.92))
        let cardWidth = size.width * 0.52
        let cardHeight = size.height * 0.6
        return ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .fill(Color.white.opacity(0.12))
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(Color.white.opacity(0.3))
                        .frame(width: 34, height: 5)
                        .padding(.top, DesignTokens.space8)
                }
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: DesignTokens.font20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                )
                .frame(width: cardWidth, height: cardHeight)
                .scaleEffect(1 - 0.12 * pull)
                .offset(y: pull * size.height * 0.3)
                .opacity(Double(1 - 0.9 * gone))

            Image(systemName: "arrow.down")
                .font(.system(size: DesignTokens.font18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .offset(y: -size.height * 0.4 + pull * size.height * 0.16)
                .opacity(Double(1 - pull))
        }
    }

    /// 上滑展开更多控制：底部控制条上方长出面板，面板内容随开合淡入
    private func expandControls(size: CGSize) -> some View {
        let open = CGFloat(ease(ramp(phase, 0.12, 0.5)) * (1 - ease(ramp(phase, 0.62, 0.95))))
        let barHeight = size.height * 0.14
        let panelMax = size.height * 0.4
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(accentColor.opacity(0.22))
                .frame(width: size.width * 0.86, height: barHeight + panelMax * open)

            VStack(spacing: DesignTokens.space8) {
                HStack(spacing: DesignTokens.space16) {
                    ForEach(0 ..< 3, id: \.self) { _ in
                        Circle()
                            .fill(Color.white.opacity(0.5))
                            .frame(width: size.width * 0.06)
                    }
                }
                HStack(spacing: DesignTokens.space8) {
                    ForEach(0 ..< 3, id: \.self) { _ in
                        Capsule()
                            .fill(Color.white.opacity(0.3))
                            .frame(width: size.width * 0.12, height: 6)
                    }
                }
            }
            .padding(.bottom, barHeight + DesignTokens.space12)
            .opacity(Double(open))

            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(Color.white.opacity(0.16))
                .frame(width: size.width * 0.86, height: barHeight)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: DesignTokens.font12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .opacity(Double(1 - open))
                        .padding(.trailing, DesignTokens.space16)
                }
        }
    }

    /// 进入全屏歌词（真实手势：小歌词窗单击，或播放页任意处左滑）。
    /// 分镜：① 播放页卡片下半部的小歌词窗先出现；② 手指**从右侧水平**落到中间一行点一下，
    /// 该行闪亮 + 一圈涟漪；③ 卡片整体**向左**滑出（左侧 chevron.left 提示方向），
    /// 露出全屏歌词形态（大标题 + 居中三行）；④ 末段淡回起点。
    /// 全程只有水平位移与淡入淡出——**没有任何向上位移**（旧版「手从下方升上来」已删除）。
    private func openFullLyrics(size: CGSize) -> some View {
        let approach = CGFloat(ease(ramp(phase, 0.10, 0.30)))
        let tap = CGFloat(ramp(phase, 0.30, 0.40))
        let slide = CGFloat(ease(ramp(phase, 0.42, 0.72)))
        // 卡片：左滑出；末段先淡出再瞬移回原位淡入（不可见时复位，不产生反向滑动错觉）
        let cardOffset = phase < 0.90 ? -slide * size.width * 1.1 : 0
        let cardOpacity: Double = phase < 0.90
            ? 1 - ramp(phase, 0.84, 0.90)
            : ramp(phase, 0.90, 1.0)
        let fingerOpacity = ramp(phase, 0.06, 0.14) * (1 - ramp(phase, 0.40, 0.48))
        let fingerX = size.width * (0.54 - 0.46 * approach)
        let fingerY = size.height * 0.22
        return ZStack {
            // 全屏歌词形态：卡片左滑后露出（大标题 + 居中三行，中间一行高亮）；
            // 末段随卡片复位一起淡出，避免循环边界「底层闪一下」
            fullLyricsForm(size: size)
                .opacity(slide * (1 - ramp(phase, 0.90, 0.98)))

            // 播放页卡片（含小歌词窗，点按后中间一行保持高亮）
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .fill(Color.white.opacity(0.07))
                .frame(width: size.width * 0.92, height: size.height * 0.9)
                .overlay {
                    playerCardContent(size: size, highlight: tap, showMiniLyrics: true)
                }
                .offset(x: cardOffset)
                .opacity(cardOpacity)

            // 点按涟漪
            Circle()
                .strokeBorder(accentColor.opacity(0.75), lineWidth: 2)
                .frame(width: 16 + 30 * tap, height: 16 + 30 * tap)
                .opacity(Double(tap * (1 - tap) * 4))
                .offset(x: size.width * 0.08, y: fingerY)

            // 手指：只在水平方向移动（右侧 → 小歌词窗）
            Image(systemName: "hand.tap.fill")
                .font(.system(size: DesignTokens.font20, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .offset(x: fingerX, y: fingerY)
                .opacity(Double(fingerOpacity))

            // 左滑方向提示
            Image(systemName: "chevron.left")
                .font(.system(size: DesignTokens.font18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .offset(x: -size.width * 0.45)
                .opacity(Double(ease(ramp(phase, 0.40, 0.52)) * (1 - 0.6 * ramp(phase, 0.78, 0.92))))
        }
    }

    /// 歌词搜索（真实手势：播放页任意处右滑）。
    /// 分镜：① 播放页卡片**向右**滑出（右侧 chevron.right 提示方向）；② 露出歌词搜索页——
    /// 顶部圆角搜索框 + 放大镜，框内字符**逐个出现**（相位分段，非真实 TextField）；
    /// ③ 下方 2–3 条结果行依次出现，选中一条（主题色描边 + 填充）后停留。
    private func searchLyrics(size: CGSize) -> some View {
        let slide = CGFloat(ease(ramp(phase, 0.08, 0.32)))
        // 卡片：右滑出；末段淡出后复位，再淡入（复位发生在不可见瞬间）
        let cardOffset = phase < 0.94 ? slide * size.width * 1.1 : 0
        let cardOpacity: Double = phase < 0.94 ? 1 : ramp(phase, 0.94, 1.0)
        let typed = [0.34, 0.42, 0.50, 0.58].filter { phase > $0 }.count
        let results = ramp(phase, 0.60, 0.78)
        return ZStack {
            // 歌词搜索页形态（下方结果行随 results 渐显，第二条保持选中）；
            // 末段随卡片复位一起淡出，避免循环边界「底层闪一下」
            searchPageForm(size: size, typed: typed, results: results)
                .opacity(slide * (1 - ramp(phase, 0.90, 0.98)))

            // 播放页卡片（无小歌词窗：搜索页是整页右滑打开的）
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .fill(Color.white.opacity(0.07))
                .frame(width: size.width * 0.92, height: size.height * 0.9)
                .overlay {
                    playerCardContent(size: size, highlight: 0, showMiniLyrics: false)
                }
                .offset(x: cardOffset)
                .opacity(cardOpacity)

            // 右滑方向提示
            Image(systemName: "chevron.right")
                .font(.system(size: DesignTokens.font18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .offset(x: size.width * 0.45)
                .opacity(Double(ease(ramp(phase, 0.06, 0.18)) * (1 - 0.6 * ramp(phase, 0.34, 0.48))))
        }
    }

    /// 播放页卡片内部：封面 +（可选）底部小歌词窗（三行，中间一行按 highlight 点亮）
    private func playerCardContent(size: CGSize, highlight: Double, showMiniLyrics: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(
                    LinearGradient(
                        colors: [accentColor.opacity(0.8), accentColor.opacity(0.3)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size.width * 0.3, height: size.width * 0.3)
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: DesignTokens.font20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                )
                .offset(y: -size.height * 0.16)

            if showMiniLyrics {
                miniLyricsPanel(size: size, highlight: highlight)
                    .offset(y: size.height * 0.24)
            }
        }
    }

    /// 小歌词窗：圆角面板 + 三行文字条（中间一行当前句）
    private func miniLyricsPanel(size: CGSize, highlight: Double) -> some View {
        let widths: [CGFloat] = [0.46, 0.58, 0.4]
        return RoundedRectangle(cornerRadius: DesignTokens.radius12)
            .fill(Color.white.opacity(0.1))
            .frame(width: size.width * 0.74, height: size.height * 0.32)
            .overlay {
                VStack(spacing: DesignTokens.space10) {
                    ForEach(0 ..< 3, id: \.self) { index in
                        Capsule()
                            .fill(
                                index == 1
                                    ? accentColor.opacity(0.35 + 0.65 * highlight)
                                    : Color.white.opacity(0.28)
                            )
                            .frame(width: size.width * widths[index], height: 7)
                    }
                }
            }
    }

    /// 全屏歌词形态：大标题 + 居中三行（中间一行高亮）
    private func fullLyricsForm(size: CGSize) -> some View {
        let widths: [CGFloat] = [0.6, 0.52, 0.44]
        let lineYs: [CGFloat] = [-0.04, 0.1, 0.24]
        return ZStack {
            Capsule()
                .fill(Color.white.opacity(0.55))
                .frame(width: size.width * 0.36, height: 10)
                .offset(y: -size.height * 0.26)

            ForEach(0 ..< 3, id: \.self) { index in
                Capsule()
                    .fill(index == 1 ? accentColor.opacity(0.85) : Color.white.opacity(0.22))
                    .frame(width: size.width * widths[index], height: 8)
                    .offset(y: size.height * lineYs[index])
            }
        }
    }

    /// 歌词搜索页形态：搜索框（放大镜 + 逐字出现的字符块）+ 三条结果行（第二条选中）
    private func searchPageForm(size: CGSize, typed: Int, results: Double) -> some View {
        let charWidths: [CGFloat] = [0.05, 0.05, 0.04, 0.06]
        let resultWidths: [CGFloat] = [0.62, 0.54, 0.46]
        return ZStack {
            // 搜索框
            RoundedRectangle(cornerRadius: DesignTokens.radius10)
                .fill(Color.white.opacity(0.12))
                .frame(width: size.width * 0.8, height: 32)
                .overlay(alignment: .leading) {
                    HStack(spacing: DesignTokens.space6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: DesignTokens.font12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        ForEach(0 ..< max(0, min(typed, charWidths.count)), id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(0.55))
                                .frame(width: size.width * charWidths[index], height: 6)
                        }
                    }
                    .padding(.leading, DesignTokens.space10)
                }
                .offset(y: -size.height * 0.32)

            // 结果行：第二条为选中行（主题色填充 + 描边）
            ForEach(0 ..< 3, id: \.self) { index in
                let appear = min(1, max(0, (results - Double(index) * 0.25) / 0.5))
                RoundedRectangle(cornerRadius: DesignTokens.radius8)
                    .fill(index == 1 ? accentColor.opacity(0.3 * appear) : Color.white.opacity(0.07 * appear))
                    .overlay {
                        RoundedRectangle(cornerRadius: DesignTokens.radius8)
                            .strokeBorder(
                                index == 1 ? accentColor.opacity(0.9 * appear) : Color.clear,
                                lineWidth: 1
                            )
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.4 * appear))
                                    .frame(width: size.width * resultWidths[index] * 0.5, height: 6)
                                    .padding(.leading, DesignTokens.space10)
                            }
                    }
                    .frame(width: size.width * resultWidths[index], height: 26)
                    .offset(y: size.height * (-0.06 + 0.18 * CGFloat(index)))
                    .opacity(appear)
            }
        }
    }

    /// 跟唱逐字高亮：中间一行按进度逐字点亮
    private func karaoke(size: CGSize) -> some View {
        let progress = ramp(phase, 0.12, 0.88)
        let lineCounts = [5, 6, 4]
        return VStack(spacing: size.height * 0.13) {
            ForEach(0 ..< lineCounts.count, id: \.self) { line in
                HStack(spacing: DesignTokens.space4) {
                    ForEach(0 ..< lineCounts[line], id: \.self) { index in
                        Capsule()
                            .fill(karaokeFill(line: line, index: index, count: lineCounts[line], progress: progress))
                            .frame(width: size.width * 0.07, height: 7)
                    }
                }
                .opacity(line == 1 ? 1 : 0.45)
            }
        }
        .overlay(alignment: .topTrailing) {
            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .padding(.trailing, DesignTokens.space8)
        }
    }

    private func karaokeFill(line: Int, index: Int, count: Int, progress: Double) -> Color {
        guard line == 1 else { return Color.white.opacity(0.22) }
        let filled = progress * Double(count)
        return Double(index) + 0.5 < filled ? accentColor : Color.white.opacity(0.22)
    }

    /// 无手势可演示：静态图标 + 一句说明（不假装有动画）
    private var staticNote: some View {
        VStack(spacing: DesignTokens.space8) {
            Image(systemName: "info.circle")
                .font(.system(size: DesignTokens.font22, weight: .regular))
                .foregroundStyle(.white.opacity(0.7))
            Text(Localized.guideDemoStaticNote)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, DesignTokens.space12)
    }
}

// MARK: - 相位工具

/// 相位区间 → 0...1 线性进度（区间外夹紧）
private func ramp(_ phase: Double, _ from: Double, _ to: Double) -> Double {
    guard to > from else { return 0 }
    return min(1, max(0, (phase - from) / (to - from)))
}

/// smoothstep：让分镜起落不那么机械
private func ease(_ t: Double) -> Double {
    t * t * (3 - 2 * t)
}
