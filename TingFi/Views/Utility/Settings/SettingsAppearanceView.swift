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
                accentKey: $deleteSettings.accentColorName,
                onChanged: { deleteSettings.save() },
                onAccentSelected: { _ in deleteSettings.save() }
            )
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
