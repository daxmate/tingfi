//
//  GuideDemoKaraoke.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 跟唱演示；Mac 设置页不含帮助目录）
//
//  跟唱控制条：上一句 / 播放 / 下一句 + 倍速 + AB 循环。
//  几何按 200×434 手机沙盒重排；歌词三行与逐字点亮在 GuideDemoPlayer 的 DemoPhoneLyrics，
//  三条跟唱引导分镜在 GuideDemoScenes。只做点按语义，不驱动 KaraokeController。
//

import SwiftUI

/// 跟唱控制条（底部升起；visible 0…1 控制升起与淡入）
struct DemoKaraokeBar: View {
    let accentColor: Color
    var visible: Double
    var abPulse: Double = 0
    var speedPulse: Double = 0
    var loopPulse: Double = 0

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            HStack(spacing: DesignTokens.space6) {
                barItem(icon: "chevron.up", title: "上一句")
                barItem(icon: "play.fill", title: nil, big: true)
                barItem(icon: "chevron.down", title: "下一句")
                chip(title: "1.0×", pulse: speedPulse, caption: "倍速")
                chip(title: "AB", pulse: abPulse + loopPulse, caption: "循环")
            }
            .padding(.horizontal, DesignTokens.space8)
            .frame(width: w * 0.92, height: 62)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DesignTokens.radius16))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.radius16)
                    .strokeBorder(.white.opacity(0.11), lineWidth: 1)
            }
            .opacity(min(1, visible * 1.3))
            .offset(y: CGFloat(1 - visible) * 70)
            .position(x: w / 2, y: h - DesignTokens.space16 - 31)
        }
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
}
