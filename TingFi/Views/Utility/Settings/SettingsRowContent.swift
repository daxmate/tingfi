//
//  SettingsRowContent.swift
//  TingFi
// target: ios-only（设置分类行；Mac 设置页在 Mac/MacSettingsView.swift）
//
//  设置入口行的展示层：真机 SettingsView / SettingsAudioView 与帮助页演示共用同一份。
//  2026-12-11 演示画布改造（批 C）：从 SettingsView.swift 的 private SettingsCategoryRow
//  与 SettingsAudioView 的入口行内联 HStack 抽出，视觉逐行未改，只把取值换成参数。
//

import SwiftUI

/// 设置分类入口行：圆角方形图标底（半透明色）+ SF Symbol + 主标题。
/// 跳转箭头由 List 里的 NavigationLink 自带（视觉对齐 iOS 系统设置）。
struct SettingsCategoryRow: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.system(size: DesignTokens.font15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.radius6, style: .continuous)
                        .fill(tint.opacity(0.16))
                )

            Text(title)
        }
    }
}

/// 子页入口行（图标 + 标题）：作为 `NavigationLink` 的 label，
/// chevron 由 List 提供；图标色与字号与真机子页一致。
struct SettingsLinkRow: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack {
            Image(systemName: systemImage)
                .foregroundColor(tint)
                .font(.system(size: DesignTokens.font20))
            Text(title)
        }
    }
}
