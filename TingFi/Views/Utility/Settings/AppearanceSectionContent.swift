//
//  AppearanceSectionContent.swift
//  TingFi
// target: ios-only（设置→外观的展示段；Mac 有独立 MacSettingsView）
//
//  设置 → 外观里「外观」分组的全部行：极简图标 / 强制深色 / 播放页毛玻璃三个开关 + 强调色网格。
//  2026-12-11 演示画布改造（批 C）：从 SettingsAppearanceView 的 Section 逐行搬出，
//  真机传 DeleteSettings 的 binding、演示传演示状态；文案 / 字号 / 间距 / 顺序 / 保存时机未改。
//  语言选择段不属于本组件（留在真机页）。
//

import SwiftUI

/// 设置 → 外观分组内容（含 Section 外壳）。
///
/// - 保存时机与迁移前一致：任一开关变化 → `onChanged()`；强调色点选 → 先写 `accentKey` 再 `onAccentSelected(key)`。
/// - 真机：`onChanged` / `onAccentSelected` 都调 `deleteSettings.save()`。
/// - 演示：绑定到演示状态，回调为空（演示画布不接管点按）。
struct AppearanceSectionContent: View {
    @Binding var minimalistIcons: Bool
    @Binding var forceDark: Bool
    @Binding var playerGlass: Bool
    @Binding var accentKey: String
    var accentPresets: [(key: String, hex: String)] = IOSAppearance.accentPresets
    var onChanged: () -> Void = {}
    var onAccentSelected: (String) -> Void = { _ in }

    var body: some View {
        Section(Localized.appearance) {
            Toggle(Localized.minimalistLibraryIcons, isOn: $minimalistIcons)
                .onChange(of: minimalistIcons) { _, _ in
                    onChanged()
                }

            Text(Localized.useSimpleIcons)
                .font(.caption)
                .foregroundColor(.secondary)

            Toggle(Localized.forceDarkMode, isOn: $forceDark)
                .onChange(of: forceDark) { _, _ in
                    onChanged()
                }

            Text(Localized.overrideSystemAppearance)
                .font(.caption)
                .foregroundColor(.secondary)

            Toggle(Localized.playerGlassBackground, isOn: $playerGlass)

            Text(Localized.playerGlassBackgroundFootnote)
                .font(.caption)
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: DesignTokens.space12) {
                // 标题用「强调色」（2026-09-17）：与 macOS 设置页同一语义、同写
                // 唯一字段 accentColorName，两端不该两个措辞。
                Text(Localized.accentColor)
                    .font(.headline)

                LazyVGrid(columns: [
                    GridItem(.flexible()),
                    GridItem(.flexible()),
                    GridItem(.flexible()),
                    GridItem(.flexible()),
                ], spacing: DesignTokens.space16) {
                    ForEach(accentPresets, id: \.key) { preset in
                        Button(action: {
                            // 唯一配色字段（2026-09-17 字段层收口）：写 token。
                            // save() 本身已发 .tingfiSettingsDidChange（设置变更唯一信号）——
                            // 不再补发第二个「配色变更」事件（.backgroundColorChanged 已退役）。
                            accentKey = preset.key
                            onAccentSelected(preset.key)
                        }) {
                            ZStack {
                                Circle()
                                    .fill(IOSAppearance.accentColor(forKey: preset.key))
                                    .frame(width: 44, height: 44)
                                    .overlay(
                                        Circle()
                                            .stroke(accentKey == preset.key ? Color.primary : Color.clear, lineWidth: 3)
                                    )

                                if accentKey == preset.key {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: DesignTokens.font16, weight: .bold))
                                        .foregroundColor(.white)
                                }
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }

            Text(Localized.chooseColorTheme)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .glassClearRowBackground()
    }
}
