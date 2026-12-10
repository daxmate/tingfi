//
//  FeatureGuideView.swift
//  TingFi
//
//  帮助中心：设置 → 功能与手势。图文列出所有隐藏手势与功能入口。
//  文案与代码真实行为一一对应（手势判定在 PlayerGestureLogic /
//  KaraokeController / CollapsiblePlayerControls 等现有实现中，本页只做展示）。
//  条目 / 分组 / 可演示动效的唯一数据源是 GuideCatalog；本页只渲染与过滤。
//

import SwiftUI

struct FeatureGuideView: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    @State private var settings = DeleteSettings.load()
    /// 帮助页搜索关键词（空 = 显示完整目录）
    @State private var query = ""

    #if os(iOS)
        /// 手势练习场入口（fullScreenCover）
        @State private var isShowingPractice = false
        /// 练习场是否已三关全过（决定状态胶囊文案；sheet 关闭时刷新）
        @State private var practiceCompleted = GesturePracticeStore().isCompleted
    #endif

    /// 目录内容（唯一数据源见 GuideCatalog）
    private var sections: [GuideCatalogSection] { GuideCatalog.sections }

    /// 搜索过滤：分组内无命中则整组不显示；空查询返回完整目录（匹配规则唯一实现见 GuideSearch）。
    private var filteredSections: [GuideCatalogSection] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return sections }
        return sections.compactMap { section in
            let entries = section.entries.filter { entry in
                GuideSearch.matches(
                    query: query,
                    title: entry.titleKey.localized,
                    detail: entry.detailKey.localized
                )
            }
            guard !entries.isEmpty else { return nil }
            return GuideCatalogSection(id: section.id, entries: entries)
        }
    }

    var body: some View {
        Group {
            if filteredSections.isEmpty {
                ContentUnavailableView {
                    Label(Localized.guideSearchEmptyTitle, systemImage: "magnifyingglass")
                } description: {
                    Text(Localized.guideSearchEmptyDetail)
                }
            } else {
                List {
                    #if os(iOS)
                        // 手势练习场入口：搜索框所在页面顶部（只在一级目录显示，搜索结果里不出现）
                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Section {
                                practiceEntryCard
                            }
                            .glassClearRowBackground()
                        }
                    #endif

                    ForEach(filteredSections) { section in
                        Section(section.titleKey.localized) {
                            ForEach(section.entries) { entry in
                                // 详情页只做「查看演示」，不放跳转按钮
                                NavigationLink {
                                    GuideEntryDetailView(entry: entry)
                                } label: {
                                    // 行外观唯一实现见 GuideEntryRow
                                    GuideEntryRow(entry: entry)
                                }
                            }
                        }
                        // 分区卡片透明（玻璃生效时清掉行背景；分隔线 / 行高 / listStyle 不碰）
                        .glassClearRowBackground()
                    }
                }
            }
        }
        .searchable(text: $query, prompt: Text(Localized.guideSearchPrompt))
        .navigationTitle(Localized.featureGuide)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
            // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
        #endif
            .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
                settings = DeleteSettings.load()
            }
        #if os(iOS)
            .fullScreenCover(isPresented: $isShowingPractice, onDismiss: {
                practiceCompleted = GesturePracticeStore().isCompleted
            }) {
                GesturePracticeView()
            }
        #endif
    }

    #if os(iOS)
        /// 练习场入口卡片（渐变底 + 状态胶囊）
        private var practiceEntryCard: some View {
            Button {
                isShowingPractice = true
            } label: {
                HStack(spacing: DesignTokens.space12) {
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: DesignTokens.font20, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))

                    VStack(alignment: .leading, spacing: DesignTokens.space2) {
                        Text(Localized.practiceTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text(Localized.practiceSubtitle)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.85))
                    }

                    Spacer(minLength: DesignTokens.space8)

                    Text(practiceCompleted ? Localized.practiceCompleted : Localized.practiceStart)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, DesignTokens.space10)
                        .padding(.vertical, DesignTokens.space6)
                        .background(Color.white.opacity(0.2), in: Capsule())
                }
                .padding(DesignTokens.space16)
                .background(
                    LinearGradient(
                        colors: [accentColor, accentColor.opacity(0.6)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: DesignTokens.radius16)
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
    #endif
}

/// 一条目录行：图标 + 标题 + 详情（帮助中心各列表共用同一份行外观）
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

#Preview {
    NavigationView {
        FeatureGuideView()
    }
}
