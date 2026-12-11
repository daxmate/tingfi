//
//  MacAppearanceSettingsView.swift
//  TingFi
//  target: macOS（TingFiMac target only）
//
//  设置 → 外观（界面分类）：外观主题三态 / 按钮外观 / 强调色 6 预设 / 跟随封面取色 /
//  播放页毛玻璃。2026-12-11 从 MacSettingsView.swift 拆出：那个文件因 T11 新增开关越过
//  结构预算 600 行线；按「先拆文件」的既有口径整段迁出（内容逐行未改）。
//

import SwiftUI

struct MacAppearanceSettingsView: View {
    /// App 强调色（macOS 上 Color.accentColor 跟随系统而非 App tint，统一读环境值）
    @Environment(\.appAccentColor) private var appAccentColor
    /// 动作条按钮外观的持久值（String；与 MacActionButton 同一个键 → 改完即时生效）
    @AppStorage(ActionButtonStyle.storageKey) private var actionButtonStyleRaw = ActionButtonStyle.defaultStyle.rawValue
    @State private var deleteSettings = DeleteSettings.load()
    /// 语言选择（App 内热切换；跟随系统 = 空字符串）
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = ""
    /// 播放页封面毛玻璃背景（与 iOS 同一个键 / 默认值）
    @AppStorage(PlayerGlassBackground.storageKey) private var playerGlassBackground = PlayerGlassBackground.enabledByDefault

    /// 当前生效主题（含旧数据迁移推导），Picker 绑定。
    private var theme: AppearanceTheme {
        AppearanceTheme.resolved(
            raw: deleteSettings.appearanceTheme,
            forceDarkMode: deleteSettings.forceDarkMode
        )
    }

    var body: some View {
        Form {
            Section(Localized.language) {
                Picker(Localized.language, selection: languageBinding) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .pickerStyle(.menu)
                .settingsAnchor(MacSettingsCatalog.appearanceLanguage)
            }

            Section(Localized.appearanceTheme) {
                Picker(Localized.appearanceTheme, selection: themeBinding) {
                    Text(Localized.themeSystem).tag(AppearanceTheme.system)
                    Text(Localized.themeDark).tag(AppearanceTheme.dark)
                    Text(Localized.themeLight).tag(AppearanceTheme.light)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .settingsAnchor(MacSettingsCatalog.appearanceTheme)
            }

            // 页面动作条按钮外观（2026-12-02）：图标（默认）/ 文字 / 图标+文字。
            Section(Localized.buttonStyleTitle) {
                Picker(Localized.buttonStyleTitle, selection: actionButtonStyleBinding) {
                    ForEach(ActionButtonStyle.allCases) { style in
                        Text(style.localizedTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .settingsAnchor(MacSettingsCatalog.appearanceActionButtonStyle)
            }

            Section(Localized.accentColor) {
                HStack(spacing: DesignTokens.space12) {
                    ForEach(MacAppearance.accentPresets, id: \.key) { preset in
                        accentSwatch(preset)
                    }
                }
                .padding(.vertical, DesignTokens.space4)
                .settingsAnchor(MacSettingsCatalog.appearanceAccentColor)
            }

            // T11（2026-12-11）：强调色跟随当前曲目封面主色（默认关，老用户视觉零变化）。
            Section(Localized.artworkAccentFollow) {
                Toggle(Localized.artworkAccentFollow, isOn: artworkAccentBinding)
                    .settingsAnchor(MacSettingsCatalog.appearanceArtworkAccent)

                Text(Localized.artworkAccentFollowFootnote)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(Localized.playerGlassBackground) {
                Toggle(Localized.playerGlassBackground, isOn: $playerGlassBackground)
                    .settingsAnchor(MacSettingsCatalog.appearancePlayerGlassBackground)

                Text(Localized.playerGlassBackgroundFootnote)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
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

    /// 动作条按钮外观绑定：@AppStorage 存 String，Picker 读写枚举。
    private var actionButtonStyleBinding: Binding<ActionButtonStyle> {
        Binding(
            get: { ActionButtonStyle.resolved(from: actionButtonStyleRaw) },
            set: { actionButtonStyleRaw = $0.rawValue }
        )
    }

    /// 跟随封面开关：写唯一设置字段并立即落盘（设置变更通知 → 注入点重算）。
    private var artworkAccentBinding: Binding<Bool> {
        Binding(
            get: { deleteSettings.artworkAccentEnabled },
            set: { newValue in
                var settings = deleteSettings
                settings.artworkAccentEnabled = newValue
                settings.save()
                deleteSettings = settings
            }
        )
    }

    private var themeBinding: Binding<AppearanceTheme> {
        Binding(
            get: { theme },
            set: { newTheme in
                var settings = deleteSettings
                settings.appearanceTheme = newTheme.rawValue
                settings.forceDarkMode = newTheme == .dark
                settings.save()
                deleteSettings = settings
            }
        )
    }

    private func accentSwatch(_ preset: (key: String, color: Color)) -> some View {
        let isSelected = deleteSettings.accentColorName == preset.key
        return Button {
            var settings = deleteSettings
            settings.accentColorName = preset.key
            // 点选具体颜色 = 回到手动模式（「手动主题优先」）。
            settings.artworkAccentEnabled = false
            settings.save()
            deleteSettings = settings
        } label: {
            ZStack {
                Circle()
                    .fill(preset.color)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? appAccentColor : Color.gray.opacity(0.3),
                                lineWidth: isSelected ? 3 : 1
                            )
                    )
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: DesignTokens.font12, weight: .bold))
                        .foregroundColor(.white)
                }
            }
        }
        .buttonStyle(.plain)
        .help(Localized.accentName(preset.key))
    }
}
