//
//  GuideEntryDetailView.swift
//  TingFi
//
// target: ios-only（帮助详情页；Mac 设置页不含帮助目录）
//
//  帮助中心条目详情：图标 + 标题、手势演示卡（GuideDemoView）、详情文案、脚注。
//  只做「查看演示」：不放「去试试」按钮，不承诺跳不到的目的地。
//

import SwiftUI

struct GuideEntryDetailView: View {
    let entry: GuideEntry

    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.space16) {
                header

                GuideDemoView(kind: entry.demo, accentColor: accentColor)

                Text(entry.detailKey.localized)
                    .font(.body)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(Localized.guideDetailFooter)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DesignTokens.space16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // 背景从系统默认白换成「演示曲目封面毛玻璃」（与真机 ArtworkGlassBackdrop 同观感）
        .background { GuideDetailGlassBackdrop(song: demoSong) }
        // 导航栏标题用目录名，正文头部给条目名，避免同一标题出现两次
        .navigationTitle(Localized.featureGuide)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 条目对应的演示曲目；无演示（.none）时用第一首，保持整页风格一致
    private var demoSong: DemoSong {
        entry.demo == .none ? DemoSong.all[0] : DemoSong.forKind(entry.demo)
    }

    /// 图标 + 条目标题（与列表行同一视觉语言）
    private var header: some View {
        HStack(alignment: .center, spacing: DesignTokens.space12) {
            Image(systemName: entry.icon)
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundColor(accentColor)
                .frame(width: 36, height: 36)
                .background(accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: DesignTokens.radius8))

            Text(entry.titleKey.localized)
                .font(.title3.weight(.semibold))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: DesignTokens.space0)
        }
    }
}

// MARK: - 封面毛玻璃背景（演示版）

/// 帮助详情页背景：演示曲目封面（既有 `DemoCoverArt`）整体模糊 + 单层均匀雾面。
/// 观感与真机 `ArtworkGlassBackdrop` 同款（雾面浅 white 0.62 / 深 black 0.36 同值）；
/// 演示不注入 AppServices / ArtworkManager，只复用既有的纯绘制封面。
private struct GuideDetailGlassBackdrop: View {
    let song: DemoSong

    @Environment(\.colorScheme) private var colorScheme

    /// 模糊半径：参考真机 `ArtworkBlurBackground` 的观感区间（40–60）
    private static let blurRadius: CGFloat = 48

    var body: some View {
        ZStack {
            DemoCoverArt(song: song, showsCaption: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 模糊后四边容易露缝：略微放大盖住（与真机模糊层同手法）
                .scaleEffect(1.15)
                .blur(radius: Self.blurRadius, opaque: true)
            scrim
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 与 `ArtworkGlassBackdrop.scrim` 同值：浅色 white 0.62 / 深色 black 0.36
    private var scrim: Color {
        colorScheme == .dark ? Color.black.opacity(0.36) : Color.white.opacity(0.62)
    }
}
