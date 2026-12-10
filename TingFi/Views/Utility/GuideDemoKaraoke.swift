//
//  GuideDemoKaraoke.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 跟唱演示；Mac 设置页不含帮助目录）
//
//  跟唱三条演示（开启 / 操作 / 退出）：三条文案讲的是三件事，演示不能共用同一个分镜。
//  共用同一套「全屏歌词三行 + 底部控制条」几何；3.5 秒一循环、TimelineView 驱动、
//  Reduce Motion 走 3 帧静态分镜（由 GuideDemoView 统一处理），全部 Shape / Text / Image。
//  手势只画点按（点按涟漪 + hand.tap.fill），没有滑动 / 上滑暗示。
//

import SwiftUI

/// 跟唱演示帧（由 GuideDemoView 在 .karaokeEnter / .karaokeControls / .karaokeExit 时调用）
struct GuideDemoKaraoke: View {
    let kind: GuideDemoKind
    let phase: Double
    let accentColor: Color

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

    /// 三条跟唱演示共用的三行纵向位置（相对卡片高度）与每行字数
    private static let karaokeLineYs: [CGFloat] = [-0.20, 0, 0.20]
    private static let karaokeLineCounts = [5, 6, 4]

    /// 三行歌词的共用绘制：每行由小胶囊拼成。
    /// `wholeLines` 内的行整行点亮（跳句 / A→B 区间）；中间一行按 `progress` 逐字点亮；
    /// `plainEmphasis` 把未点亮字符提亮到「普通歌词」色（退出跟唱后的整行统一色）。
    private func karaokeLines(
        size: CGSize,
        progress: Double,
        wholeLines: Set<Int> = [],
        plainEmphasis: Double = 0
    ) -> some View {
        let lineCounts = Self.karaokeLineCounts
        return ZStack {
            ForEach(0 ..< lineCounts.count, id: \.self) { line in
                HStack(spacing: DesignTokens.space4) {
                    ForEach(0 ..< lineCounts[line], id: \.self) { index in
                        Capsule()
                            .fill(
                                karaokeFill(
                                    line: line,
                                    index: index,
                                    progress: progress,
                                    wholeLine: wholeLines.contains(line),
                                    plainEmphasis: plainEmphasis
                                )
                            )
                            .frame(width: size.width * 0.07, height: 7)
                    }
                }
                .opacity(wholeLines.contains(line) || line == 1 ? 1 : 0.45)
                .offset(y: size.height * Self.karaokeLineYs[line])
            }
        }
    }

    private func karaokeFill(
        line: Int,
        index: Int,
        progress: Double,
        wholeLine: Bool,
        plainEmphasis: Double
    ) -> Color {
        if wholeLine { return accentColor }
        let base = Color.white.opacity(line == 1 ? 0.22 + 0.33 * plainEmphasis : 0.22)
        guard line == 1 else { return base }
        return Double(index) + 0.5 < progress * Double(Self.karaokeLineCounts[line]) ? accentColor : base
    }

    /// 跟唱控制条（底部）：三个圆按钮（上一句 / 播放暂停 / 下一句）+ 倍速 / 单句循环 / AB 胶囊。
    /// `visible` 1 = 升起到位，0 = 收在下方；三个 pulse 给 AB / 倍速 / 单句循环做点按脉冲。
    private func karaokeControlBar(
        size: CGSize,
        visible: Double,
        abPulse: Double = 0,
        speedPulse: Double = 0,
        loopPulse: Double = 0
    ) -> some View {
        let barHeight = size.height * 0.16
        let button = size.height * 0.075
        let icons = ["chevron.up", "play.fill", "chevron.down"]
        return HStack(spacing: DesignTokens.space10) {
            ForEach(Array(icons.enumerated()), id: \.offset) { item in
                Circle()
                    .fill(Color.white.opacity(0.2))
                    .overlay {
                        Image(systemName: item.element)
                            .font(.system(size: DesignTokens.font9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(width: button, height: button)
            }

            KaraokeDemoChip(title: "1.0x", pulse: speedPulse, accentColor: accentColor, height: button)
            KaraokeDemoChip(title: nil, systemImage: "repeat", pulse: loopPulse, accentColor: accentColor, height: button)
            KaraokeDemoChip(title: "AB", pulse: abPulse, accentColor: accentColor, height: button)
        }
        .padding(.horizontal, DesignTokens.space10)
        .frame(width: size.width * 0.9, height: barHeight)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
        .opacity(visible)
        .offset(y: CGFloat(1 - visible) * size.height * 0.32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// 点按涟漪：描边圆随 progress 扩大并淡出；progress 不在 (0,1) 内时完全不画
    private func tapRipple(dx: CGFloat, dy: CGFloat, progress: Double) -> some View {
        let shown = progress > 0.001 && progress < 0.999
        return Circle()
            .strokeBorder(accentColor.opacity(shown ? 0.65 * (1 - progress) : 0), lineWidth: 2)
            .frame(width: 12 + 34 * CGFloat(progress), height: 12 + 34 * CGFloat(progress))
            .offset(x: dx, y: dy)
    }

    // MARK: 三条分镜

    /// 双击开启跟唱。分镜：① 全屏歌词三行居中；② 页面中部先后两次点按涟漪（第二圈稍偏），
    /// 中间行开始逐字点亮；③ 底部控制条从下方升起（圆按钮 + 倍速 / 循环 / AB 胶囊），
    /// 右上亮起麦克风角标。暗示「双击 → 控制条出现 + 跟唱开始」，而非单纯的高亮。
    private func karaokeEnter(size: CGSize) -> some View {
        let tap = CGPoint(x: -size.width * 0.16, y: size.height * 0.02)
        let firstTap = ramp(phase, 0.08, 0.26)
        let secondTap = ramp(phase, 0.16, 0.32)
        let bar = ease(ramp(phase, 0.28, 0.44))
        let progress = ramp(phase, 0.40, 0.88)
        let cycleFade = min(1, ramp(phase, 0, 0.04)) * (1 - ramp(phase, 0.94, 1.0))
        return ZStack {
            karaokeLines(size: size, progress: progress)

            tapRipple(dx: tap.x, dy: tap.y, progress: firstTap)
            tapRipple(dx: tap.x + size.width * 0.10, dy: tap.y + size.height * 0.09, progress: secondTap)

            Image(systemName: "hand.tap.fill")
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .offset(x: tap.x - size.width * 0.02, y: tap.y - size.height * 0.07)
                .opacity(Double(ramp(phase, 0.04, 0.10) * (1 - ramp(phase, 0.28, 0.36))))

            karaokeControlBar(size: size, visible: bar)

            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .offset(x: size.width * 0.5 - DesignTokens.space20, y: -size.height * 0.5 + DesignTokens.space16)
                .opacity(bar)
        }
        .clipped()
        .opacity(cycleFade)
    }

    /// 跟唱模式内操作。分镜：① 控制条常显；② 手指点第二行歌词 → 该行整行高亮（跳句）；
    /// ③ AB 按钮脉冲（以当前句为 A），再点第三行 → 两行之间出现 A→B 区间色块；
    /// ④ 倍速 / 单句循环按钮各轻脉冲一次。全程只有点按，没有滑动手势。
    private func karaokeControls(size: CGSize) -> some View {
        let jumped = phase >= 0.14
        let band = ramp(phase, 0.48, 0.60)
        let rows: Set<Int> = band > 0 ? [1, 2] : (jumped ? [1] : [])
        let firstTap = ramp(phase, 0.08, 0.22)
        let secondTap = ramp(phase, 0.42, 0.56)
        let abPulse = pulse(phase, at: 0.34)
        let speedPulse = pulse(phase, at: 0.68)
        let loopPulse = pulse(phase, at: 0.80)
        let cycleFade = min(1, ramp(phase, 0, 0.04)) * (1 - ramp(phase, 0.94, 1.0))
        let jumpY = size.height * Self.karaokeLineYs[1]
        let endY = size.height * Self.karaokeLineYs[2]
        return ZStack {
            // A→B 区间：两行之间的一条圆角色块（垫在歌词后面）
            RoundedRectangle(cornerRadius: DesignTokens.radius8)
                .fill(accentColor.opacity(0.14))
                .frame(width: size.width * 0.5, height: endY - jumpY + size.height * 0.12)
                .offset(y: (jumpY + endY) / 2)
                .opacity(band)

            karaokeLines(size: size, progress: 0, wholeLines: rows)

            tapRipple(dx: size.width * 0.16, dy: jumpY, progress: firstTap)
            tapRipple(dx: size.width * 0.04, dy: endY, progress: secondTap)

            Image(systemName: "hand.tap.fill")
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .offset(x: size.width * 0.14, y: jumpY - size.height * 0.07)
                .opacity(Double(ramp(phase, 0.04, 0.08) * (1 - ramp(phase, 0.20, 0.26))))

            Image(systemName: "hand.tap.fill")
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .offset(x: size.width * 0.02, y: endY - size.height * 0.07)
                .opacity(Double(ramp(phase, 0.40, 0.44) * (1 - ramp(phase, 0.54, 0.60))))

            karaokeControlBar(
                size: size,
                visible: 1,
                abPulse: abPulse,
                speedPulse: speedPulse,
                loopPulse: loopPulse
            )

            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .offset(x: size.width * 0.5 - DesignTokens.space20, y: -size.height * 0.5 + DesignTokens.space16)
        }
        .clipped()
        .opacity(cycleFade)
    }

    /// 退出跟唱。分镜：① 起手是跟唱态（中间行逐字点亮、底部控制条在）；
    /// ② 页面中部两次点按涟漪后，逐字高亮停住；③ 控制条向下收起，歌词回落为整行统一色
    /// （无逐字填充）。全程只有点按，没有滑动手势。
    private func karaokeExit(size: CGSize) -> some View {
        let tap = CGPoint(x: -size.width * 0.14, y: -size.height * 0.02)
        let firstTap = ramp(phase, 0.08, 0.24)
        let secondTap = ramp(phase, 0.16, 0.32)
        let frozen = 0.35 + min(ramp(phase, 0, 0.30), 0.25)
        let plain = ramp(phase, 0.40, 0.60)
        let progress = frozen * (1 - plain)
        let bar = 1 - ease(ramp(phase, 0.36, 0.56))
        let cycleFade = min(1, ramp(phase, 0, 0.04)) * (1 - ramp(phase, 0.94, 1.0))
        return ZStack {
            karaokeLines(size: size, progress: progress, plainEmphasis: plain)

            tapRipple(dx: tap.x, dy: tap.y, progress: firstTap)
            tapRipple(dx: tap.x + size.width * 0.09, dy: tap.y + size.height * 0.08, progress: secondTap)

            Image(systemName: "hand.tap.fill")
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .offset(x: tap.x - size.width * 0.02, y: tap.y + size.height * 0.06)
                .opacity(Double(ramp(phase, 0.04, 0.10) * (1 - ramp(phase, 0.28, 0.36))))

            karaokeControlBar(size: size, visible: bar)

            Image(systemName: "music.mic")
                .font(.system(size: DesignTokens.font16, weight: .medium))
                .foregroundStyle(accentColor.opacity(0.9))
                .offset(x: size.width * 0.5 - DesignTokens.space20, y: -size.height * 0.5 + DesignTokens.space16)
                .opacity(bar)
        }
        .clipped()
        .opacity(cycleFade)
    }
}

/// 控制条上的胶囊按钮（倍速 / 单句循环 / AB）：pulse 0→1 时放大并加亮。
private struct KaraokeDemoChip: View {
    let title: String?
    var systemImage: String?
    let pulse: Double
    let accentColor: Color
    let height: CGFloat

    var body: some View {
        ZStack {
            Capsule()
                .fill(accentColor.opacity(0.15 + 0.45 * pulse))
            Capsule()
                .strokeBorder(accentColor.opacity(0.3 + 0.6 * pulse), lineWidth: 1)
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: DesignTokens.font9, weight: .semibold))
            } else if let title {
                Text(title)
                    .font(.system(size: DesignTokens.font9, weight: .semibold))
            }
        }
        .foregroundStyle(.white.opacity(0.9))
        .frame(width: height * 1.9, height: height)
        .scaleEffect(CGFloat(1 + 0.14 * pulse))
    }
}

/// 单次点按脉冲：`center` 附近 ±halfWidth 内 0 → 1 → 0
private func pulse(_ phase: Double, at center: Double, halfWidth: Double = 0.05) -> Double {
    let distance = abs(phase - center)
    guard distance < halfWidth else { return 0 }
    return ease(1 - distance / halfWidth)
}
