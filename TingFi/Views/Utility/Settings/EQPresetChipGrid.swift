//
//  EQPresetChipGrid.swift
//  TingFi
// target: ios-only（EQ 设置页的预设 chip 网格与全局增益行；Mac 对应 MacEQSettingsView）
//
//  2026-12-11 演示画布改造（批 C）：从 EQSettingsView 抽出两处展示件——
//    · 内置预设 chip 网格（2 列，7 内置 + 自定义）
//    · 全局增益行（标题 + 数值 + 滑杆）
//  真机与帮助页演示调同一份；字号 / 材质 / 圆角 / 选中态逐行未改，只把取值换成参数。
//

import SwiftUI

/// 内置预设 chip 网格：真机 EQSettingsView 与帮助页演示共用同一份。
struct EQPresetChipGrid: View {
    /// 预设顺序（key 用于选中判定与点击回传，title 已本地化）
    let presets: [(key: String, title: String)]
    let selectedKey: String?
    let accentColor: Color
    let onSelect: (String) -> Void

    /// 列数与间距（演示命中区按同一份换算 chip 矩形）
    static let columnCount = 2
    static let columnSpacing = DesignTokens.space8
    static let rowSpacing = DesignTokens.space8

    var body: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: Self.columnSpacing),
                count: Self.columnCount
            ),
            spacing: Self.rowSpacing
        ) {
            ForEach(presets, id: \.key) { preset in
                chip(key: preset.key, title: preset.title)
            }
        }
        .padding(.vertical, DesignTokens.space4)
    }

    private func chip(key: String, title: String) -> some View {
        let isSelected = selectedKey == key
        return Button {
            onSelect(key)
        } label: {
            Text(title)
                .font(.subheadline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DesignTokens.space8)
                // 预设 chip：未选中用薄材质 + 细描边（不再用实心 systemGray6，避免在封面玻璃上成白块）；
                // 选中仍用强调色，白字。2026-11-23 真机反馈。
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.radius8, style: .continuous)
                        .fill(isSelected ? AnyShapeStyle(accentColor) : AnyShapeStyle(.ultraThinMaterial))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.radius8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isSelected ? 0 : 0.08), lineWidth: 1)
                }
                .foregroundColor(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

extension EQPresetChipGrid {
    /// 内置 7 预设 + 自定义（真机与演示同一份顺序）
    static var builtinPresets: [(key: String, title: String)] {
        BuiltinEQPresets.all.map { (key: $0.key, title: $0.localizedName) }
            + [(key: BuiltinEQPresets.customKey, title: Localized.presetCustom)]
    }
}

/// 全局增益行：标题 + 数值 + 滑杆（-30…30 dB，步进 0.5）。
struct EQGlobalGainRow: View {
    @Binding var gain: Double
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack {
                Text(Localized.globalGain)
                Spacer()
                Text("\(gain, specifier: "%.1f")dB")
                    .foregroundColor(.secondary)
            }

            Slider(value: $gain, in: -30 ... 30, step: 0.5)
                .tint(accentColor)
        }
    }
}
