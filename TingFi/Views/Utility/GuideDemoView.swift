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
                case .tapLyrics:
                    tapLyrics(size: proxy.size)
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

    /// 点歌词行：手指落到第二行，行高亮 + 一次涟漪
    private func tapLyrics(size: CGSize) -> some View {
        let move = CGFloat(ease(ramp(phase, 0.08, 0.42)))
        let tap = CGFloat(ramp(phase, 0.42, 0.62))
        let hold = CGFloat(1 - 0.55 * ramp(phase, 0.85, 1.0))
        let lineYs: [CGFloat] = [-size.height * 0.24, 0, size.height * 0.24]
        let widths: [CGFloat] = [0.62, 0.72, 0.55]
        return ZStack {
            ForEach(0 ..< 3, id: \.self) { index in
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: size.width * widths[index], height: 7)
                    .offset(y: lineYs[index])
            }

            Capsule()
                .fill(accentColor.opacity(0.9))
                .frame(width: size.width * widths[1], height: 7)
                .opacity(Double(tap * hold))

            Circle()
                .strokeBorder(accentColor.opacity(0.7), lineWidth: 2)
                .frame(width: 30 + 26 * tap)
                .opacity(Double(tap * (1 - tap) * 4 * hold))

            Image(systemName: "hand.tap.fill")
                .font(.system(size: DesignTokens.font20, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .offset(y: size.height * 0.38 * (1 - move))
                .opacity(Double(1 - 0.7 * tap))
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
