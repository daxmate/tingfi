//
//  LyricsSourceBadge.swift
//  TingFi
//
//  歌词搜索候选的来源标签（网易云 / lrclib，iOS / macOS 共用）。
//  视觉口径（2026-12-08 用户拍板）：低饱和胶囊 = 同色低不透明度底 + 同色文字 + 1px 同色描边，
//  两档同一公式、只靠文字区分，避免实色底 + 白字在浅色列表里抢眼。
//

import SwiftUI

/// 歌词来源胶囊（来源配色唯一实现：搜索结果行双端共用）。
struct LyricsSourceBadge: View {
    let source: LyricsSearchCandidate.Source

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(source.displayName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, DesignTokens.space8)
            .padding(.vertical, DesignTokens.space4)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: DesignTokens.radius6))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.radius6)
                    .stroke(tint.opacity(0.28), lineWidth: 1)
            )
    }

    /// 去饱和品牌色：深色模式略提亮，保证两种模式下的文字对比度。
    /// 取值口径：浅色 网易云 (0.68, 0.26, 0.22) / lrclib (0.24, 0.42, 0.66)，
    /// 按胶囊底（tint 12% 叠白底）计算文字对比度约 4.9:1 / 4.6:1，达到 WCAG AA 4.5:1；
    /// 深色取同色相提亮档，避免低不透明度底在暗背景上失色。
    private var tint: Color {
        switch (source, colorScheme) {
        case (.netease, .dark):
            return Color(red: 0.88, green: 0.55, blue: 0.50)
        case (.netease, _):
            return Color(red: 0.68, green: 0.26, blue: 0.22)
        case (.lrclib, .dark):
            return Color(red: 0.55, green: 0.72, blue: 0.93)
        case (.lrclib, _):
            return Color(red: 0.24, green: 0.42, blue: 0.66)
        }
    }
}
