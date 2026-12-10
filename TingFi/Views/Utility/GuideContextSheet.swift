//
//  GuideContextSheet.swift
//  TingFi
//
// target: ios-only（播放页 / 全屏歌词页 / 同步设置页的「?」帮助入口）
//
//  页面级帮助：半屏 sheet 只列与当前页相关的条目。条目仍来自 GuideCatalog
//  （GuideCatalog.entries(for:) 按 id 引用，不复制条目），行 / 详情 / 全部帮助
//  都复用帮助中心既有视图：
//    · GuideEntryRow      — 目录行外观（FeatureGuideView 与本 sheet 共用一份）
//    · GuideEntryDetailView — 条目详情（含演示）
//    · FeatureGuideView   — 完整目录（sheet 内 push）
//  GuideHelpButton 是三处入口共用的「?」按钮（播放页 / 歌词页 / 同步页）。
//

import SwiftUI

/// 页面级帮助 sheet：只列 context 相关的条目
struct GuideContextSheet: View {
    let context: GuideContext

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // 顶部一句上下文说明：这里只列本页相关条目，完整目录在下方入口
                Section {
                    Text(Localized.guideContextFooter)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    ForEach(GuideCatalog.entries(for: context)) { entry in
                        NavigationLink {
                            GuideEntryDetailView(entry: entry)
                        } label: {
                            GuideEntryRow(entry: entry)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        FeatureGuideView()
                    } label: {
                        Label(Localized.guideContextAll, systemImage: "list.bullet")
                    }
                }
            }
            .navigationTitle(GuideCatalog.titleKey(for: context).localized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("close".localized)
                }
            }
        }
        // 半屏优先；medium 高度下内容可滚动（List 自带），上拖可到 large
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// 一条目录行：图标 + 标题 + 详情（帮助中心与页面级 sheet 共用同一份行外观）
struct GuideEntryRow: View {
    let entry: GuideEntry

    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.space12) {
            Image(systemName: entry.icon)
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundColor(accentColor)
                .frame(width: 28, height: 28)
                .background(accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: DesignTokens.radius8))

            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                Text(entry.titleKey.localized)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)

                Text(entry.detailKey.localized)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, DesignTokens.space2)
    }
}

/// 页面帮助入口按钮（播放页 / 歌词页 / 同步页共用）：32pt 圆形「?」，毛玻璃底
struct GuideHelpButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "questionmark")
                .font(.system(size: DesignTokens.font14, weight: .semibold))
                .foregroundColor(.primary)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Localized.guideContextButtonA11y)
    }
}
