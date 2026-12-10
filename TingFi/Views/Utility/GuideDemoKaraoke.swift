//
//  GuideDemoKaraoke.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 跟唱演示；Mac 设置页不含帮助目录）
//
//  跟唱三条演示（开启 / 操作 / 退出）：三条文案讲的是三件事，演示不能共用同一个分镜。
//  共用同一套「全屏歌词三行 + 底部控制条」几何；3.5 秒一循环、TimelineView 驱动、
//  Reduce Motion 走 3 帧静态分镜（由 GuideDemoView 统一处理）。
//  歌词用演示曲目（DemoSong）的真实文案：中间行逐字从灰变白，控制条升起用 back 缓动。
//  手势只画点按（白色实心点 + 扩散环），没有滑动 / 上滑暗示。
//

import SwiftUI

/// 跟唱演示帧（由 GuideDemoView 在 .karaokeEnter / .karaokeControls / .karaokeExit 时调用）
struct GuideDemoKaraoke: View {
    let kind: GuideDemoKind
    let phase: Double
    let accentColor: Color

    private var song: DemoSong { DemoSong.forKind(kind) }

    /// 三行歌词的纵向位置（相对卡片高度）
    private static let lineYs: [CGFloat] = [0.34, 0.50, 0.66]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                switch kind {
                case .karaokeEnter:
                    karaokeEnter(size: proxy.size)
                case .karaokeControls:
                    karaokeControls(size: proxy.size)
                case .karaokeExit:
                    karaokeExit(size: proxy.size)
                default:
                    EmptyView()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    // MARK: 共用几何

    /// 三行歌词：中间一行按 progress 逐字点亮；whole 内的行整行亮（跳句 / AB 区间）；
    /// plain 把逐字色退回普通歌词色（退出跟唱）。
    private func rows(
        size: CGSize,
        progress: Double,
        whole: Set<Int>,
        plain: Double
    ) -> some View {
        let lines = [song.lyrics[0], song.lyrics[2], song.lyrics[3]]
        return ZStack {
            ForEach(0 ..< 3, id: \.self) { row in
                lyricRow(
                    text: lines[row],
                    row: row,
                    progress: progress,
                    whole: whole.contains(row),
                    plain: plain
                )
                .position(x: size.width / 2, y: size.height * Self.lineYs[row])
            }
        }
    }

    private func lyricRow(
        text: String,
        row: Int,
        progress: Double,
        whole: Bool,
        plain: Double
    ) -> some View {
        let characters = Array(text)
        let lit = progress * Double(characters.count)
        let active = row == 1
        return HStack(spacing: DesignTokens.space0) {
            ForEach(Array(characters.enumerated()), id: \.offset) { item in
                Text(String(item.element))
                    .font(
                        .system(
                            size: active ? DesignTokens.font16 : DesignTokens.font13,
                            weight: active ? .semibold : .regular
                        )
                    )
                    .foregroundStyle(
                        .white.opacity(color(row: row, index: item.offset, lit: lit, whole: whole, plain: plain))
                    )
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func color(row: Int, index: Int, lit: Double, whole: Bool, plain: Double) -> Double {
        if whole { return 0.96 }
        guard row == 1 else { return 0.34 }
        if plain > 0 { return 0.62 * plain + 0.30 * (1 - plain) }
        return Double(index) + 0.5 < lit ? 0.96 : 0.30
    }

    /// 跟唱控制条：上一句 / 播放 / 下一句 + 1.0× + AB 循环
    private func controlBar(
        size: CGSize,
        visible: Double,
        abPulse: Double = 0,
        speedPulse: Double = 0,
        loopPulse: Double = 0
    ) -> some View {
        let barHeight = size.height * 0.26
        return HStack(spacing: DesignTokens.space8) {
            barItem(icon: "chevron.up", title: "上一句")
            barItem(icon: "play.fill", title: nil, big: true)
            barItem(icon: "chevron.down", title: "下一句")
            chip(title: "1.0×", pulse: speedPulse, caption: "倍速")
            chip(title: "AB", pulse: abPulse + loopPulse, caption: "循环")
        }
        .padding(.horizontal, DesignTokens.space10)
        .frame(width: size.width * 0.94, height: barHeight)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DesignTokens.radius16))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .strokeBorder(.white.opacity(0.11), lineWidth: 1)
        }
        .opacity(min(1, visible * 1.3))
        .offset(y: CGFloat(1 - visible) * (barHeight + DesignTokens.space16))
        .position(x: size.width / 2, y: size.height - barHeight / 2 - DesignTokens.space4)
    }

    private func barItem(icon: String, title: String?, big: Bool = false) -> some View {
        VStack(spacing: DesignTokens.space2) {
            Image(systemName: icon)
                .font(.system(size: big ? DesignTokens.font16 : DesignTokens.font13, weight: .semibold))
            if let title {
                Text(title)
                    .font(.system(size: DesignTokens.font8))
            }
        }
        .foregroundStyle(.white.opacity(0.86))
        .frame(maxWidth: .infinity)
    }

    private func chip(title: String, pulse: Double, caption: String) -> some View {
        VStack(spacing: DesignTokens.space2) {
            Text(title)
                .font(.system(size: DesignTokens.font9, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, DesignTokens.space6)
                .padding(.vertical, DesignTokens.space2)
                .background(accentColor.opacity(0.18 + 0.5 * pulse), in: Capsule())
            Text(caption)
                .font(.system(size: DesignTokens.font8))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
        .scaleEffect(CGFloat(1 + 0.08 * pulse))
    }

    // MARK: 三条分镜

    /// 双击开启跟唱：中间行逐字亮起，控制条从下方 back 缓动升起，右上麦克风角标点亮。
    private func karaokeEnter(size: CGSize) -> some View {
        let first = ramp(phase, 0.10, 0.24)
        let second = ramp(phase, 0.18, 0.32)
        let rise = backOut(ramp(phase, 0.30, 0.54))
        let progress = ramp(phase, 0.46, 0.90)
        let fingerFade = ramp(phase, 0.06, 0.12) * (1 - ramp(phase, 0.32, 0.40))
        let cycleFade = min(1, ramp(phase, 0, 0.04)) * (1 - ramp(phase, 0.94, 1.0))
        let tap = CGPoint(x: size.width * 0.5, y: size.height * Self.lineYs[1])
        return ZStack {
            DemoGlassBackdrop(song: song)
            rows(size: size, progress: progress, whole: [], plain: 0)

            DemoFinger(tap: first)
                .position(x: tap.x, y: tap.y)
                .opacity(fingerFade)
            DemoFinger(tap: second)
                .position(x: tap.x + size.width * 0.08, y: tap.y + size.height * 0.06)
                .opacity(fingerFade)

            controlBar(size: size, visible: rise)

            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .position(x: size.width - DesignTokens.space16, y: DesignTokens.space16)
                .opacity(rise)
        }
        .clipped()
        .opacity(cycleFade)
    }

    /// 跟唱模式内操作：点第二行跳句 → 该行整行亮；AB 脉冲 → 两行之间出现区间色块；
    /// 倍速 / 循环各轻脉冲一次。全程只有点按。
    private func karaokeControls(size: CGSize) -> some View {
        let jumped = phase >= 0.14
        let band = ramp(phase, 0.46, 0.58)
        let whole: Set<Int> = band > 0 ? [1, 2] : (jumped ? [1] : [])
        let first = ramp(phase, 0.08, 0.22)
        let second = ramp(phase, 0.40, 0.54)
        let abPulse = pulse(phase, at: 0.32)
        let speedPulse = pulse(phase, at: 0.66)
        let loopPulse = pulse(phase, at: 0.78)
        let fingerFade = (1 - ramp(phase, 0.54, 0.62))
        let cycleFade = min(1, ramp(phase, 0, 0.04)) * (1 - ramp(phase, 0.94, 1.0))
        let y1 = size.height * Self.lineYs[1]
        let y2 = size.height * Self.lineYs[2]
        return ZStack {
            DemoGlassBackdrop(song: song)

            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(accentColor.opacity(0.16))
                .frame(width: size.width * 0.82, height: y2 - y1 + size.height * 0.1)
                .position(x: size.width / 2, y: (y1 + y2) / 2)
                .opacity(band)

            rows(size: size, progress: 0, whole: whole, plain: 0)

            DemoFinger(tap: first)
                .position(x: size.width * 0.42, y: y1)
                .opacity(fingerFade)
            DemoFinger(tap: second)
                .position(x: size.width * 0.38, y: y2)
                .opacity(fingerFade)

            controlBar(
                size: size,
                visible: 1,
                abPulse: abPulse,
                speedPulse: speedPulse,
                loopPulse: loopPulse
            )

            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .position(x: size.width - DesignTokens.space16, y: DesignTokens.space16)
        }
        .clipped()
        .opacity(cycleFade)
    }

    /// 退出跟唱：逐字高亮停住 → 控制条向下收起 → 歌词退回整行普通色。
    private func karaokeExit(size: CGSize) -> some View {
        let frozen = 0.35 + min(ramp(phase, 0.02, 0.26), 0.25)
        let plain = ramp(phase, 0.44, 0.66)
        let progress = frozen * (1 - plain)
        let bar = 1 - ease(ramp(phase, 0.40, 0.62))
        let first = ramp(phase, 0.10, 0.24)
        let second = ramp(phase, 0.18, 0.32)
        let fingerFade = ramp(phase, 0.06, 0.12) * (1 - ramp(phase, 0.32, 0.40))
        let cycleFade = min(1, ramp(phase, 0, 0.04)) * (1 - ramp(phase, 0.94, 1.0))
        let tap = CGPoint(x: size.width * 0.46, y: size.height * Self.lineYs[1])
        return ZStack {
            DemoGlassBackdrop(song: song)
            rows(size: size, progress: progress, whole: [], plain: plain)

            DemoFinger(tap: first)
                .position(x: tap.x, y: tap.y)
                .opacity(fingerFade)
            DemoFinger(tap: second)
                .position(x: tap.x + size.width * 0.08, y: tap.y + size.height * 0.05)
                .opacity(fingerFade)

            controlBar(size: size, visible: bar)

            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .position(x: size.width - DesignTokens.space16, y: DesignTokens.space16)
                .opacity(bar)
        }
        .clipped()
        .opacity(cycleFade)
    }
}

/// 单次点按脉冲：center 附近 ±halfWidth 内 0 → 1 → 0
private func pulse(_ phase: Double, at center: Double, halfWidth: Double = 0.05) -> Double {
    let distance = abs(phase - center)
    guard distance < halfWidth else { return 0 }
    return ease(1 - distance / halfWidth)
}
