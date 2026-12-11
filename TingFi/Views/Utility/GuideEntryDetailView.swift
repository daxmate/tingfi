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
        // 与设置页同源：当前曲目封面毛玻璃（开关关闭 / 无当前曲目时自动回落装饰底）
        .artworkGlassGroupedList { Color(.systemGroupedBackground) }
        // 导航栏标题用目录名，正文头部给条目名，避免同一标题出现两次
        .navigationTitle(Localized.featureGuide)
        .navigationBarTitleDisplayMode(.inline)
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
