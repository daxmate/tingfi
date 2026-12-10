//
//  GuideDemoView.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 手势演示；Mac 设置页不含帮助目录）
//
//  帮助详情页的手势演示卡：3.5 秒一循环，用 TimelineView(.animation) 按时间算相位——
//  **不用** repeatForever 常驻动画，页面不可见时随 TimelineView 自然停。
//  Reduce Motion 为真时不跑时间轴，改为并排 3 帧静态分镜（同一套几何 + 固定相位）。
//  演示画面本身是「真实播放页的微缩版」：真封面（GuideDemoArtwork 原生绘制）+ 真毛玻璃
//  底 + 真字号层级；播放页相关分镜在 GuideDemoPlayer，跟唱三条在 GuideDemoKaraoke。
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
                case .artworkSwipe, .pullClose, .expandControls, .openFullLyrics, .searchLyrics:
                    DemoPlayerScene(kind: kind, phase: phase, accentColor: accentColor)
                case .karaokeEnter, .karaokeControls, .karaokeExit:
                    GuideDemoKaraoke(kind: kind, phase: phase, accentColor: accentColor)
                case .none:
                    staticNote
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
        }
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
func ramp(_ phase: Double, _ from: Double, _ to: Double) -> Double {
    guard to > from else { return 0 }
    return min(1, max(0, (phase - from) / (to - from)))
}

/// smoothstep：让分镜起落不那么机械
func ease(_ t: Double) -> Double {
    t * t * (3 - 2 * t)
}

/// 五阶缓出：起步快、收尾慢（封面滑出 / 全屏歌词推开用）
func outQuint(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    return 1 - pow(1 - x, 5)
}

/// back 缓出：末段轻微过冲（跟唱控制条升起用）
func backOut(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    let c = 1.70158
    let y = x - 1
    return 1 + (c + 1) * y * y * y + c * y * y
}
