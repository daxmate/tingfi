//
//  SettingsAppearanceView.swift
//  TingFi
// target: ios-only
//
//  设置 → 外观（原 SettingsView 的 appearance Section，2026-11-12 设置页分类化迁移）。
//  文案 / 存储字段 / 默认值 / 显示顺序与迁移前逐行一致。
//

import SwiftUI

struct SettingsAppearanceView: View {
    @State private var deleteSettings = DeleteSettings.load()
    /// 语言选择（App 内热切换；跟随系统 = 空字符串）
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = ""
    /// 播放页封面毛玻璃背景（键与默认值唯一来源见 `PlayerGlassBackground`）
    @AppStorage(PlayerGlassBackground.storageKey) private var playerGlassBackground = PlayerGlassBackground.enabledByDefault

    var body: some View {
        Form {
            Section(Localized.language) {
                Picker(Localized.language, selection: languageBinding) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .pickerStyle(.menu)
            }
            .glassClearRowBackground()

            AppearanceSectionContent(
                minimalistIcons: $deleteSettings.minimalistIcons,
                forceDark: $deleteSettings.forceDarkMode,
                playerGlass: $playerGlassBackground,
                accentKey: accentKeyBinding,
                onChanged: { deleteSettings.save() },
                // 点选具体颜色 = 回到手动模式（「手动主题优先」）：跟随封面自动关，避免用户
                // 选了颜色却被封面主色盖住。
                onAccentSelected: { _ in
                    deleteSettings.artworkAccentEnabled = false
                    deleteSettings.save()
                }
            )
            .glassClearRowBackground()

            // T11（2026-12-11）：强调色跟随当前曲目封面主色（默认关，老用户视觉零变化）。
            Section(Localized.artworkAccentFollow) {
                Toggle(Localized.artworkAccentFollow, isOn: $deleteSettings.artworkAccentEnabled)
                    .onChange(of: deleteSettings.artworkAccentEnabled) { _, _ in
                        deleteSettings.save()
                    }

                Text(Localized.artworkAccentFollowFootnote)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .glassClearRowBackground()
        }
        // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        .navigationTitle(Localized.appearance)
        .navigationBarTitleDisplayMode(.inline)
        // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
        .toolbarBackground(.clear, for: .navigationBar)
        .toolbarBackground(.clear, for: .automatic)
    }

    /// 配色绑定：读当前 token 做选中态、写唯一配色字段（iOS 侧唯一读写点）。
    /// 分段组件只接 Binding，不自己读设置（AppearanceSectionContent 真机/演示共用）。
    private var accentKeyBinding: Binding<String> {
        Binding(
            get: { deleteSettings.accentColorName },
            set: { deleteSettings.accentColorName = $0 }
        )
    }

    /// 语言选择绑定：写持久化（含 AppleLanguages），AppStorage 触发本页重绘。
    private var languageBinding: Binding<AppLanguage> {
        Binding(
            get: { AppLanguage(rawValue: appLanguageRaw) ?? .system },
            set: { language in
                AppLanguage.apply(language)
                appLanguageRaw = language.storageValue
            }
        )
    }
}

#Preview {
    NavigationView {
        SettingsAppearanceView()
    }
}
