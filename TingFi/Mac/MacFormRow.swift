//
//  MacFormRow.swift
//  TingFi
//  TingFiMac target only.
//
//  macOS 表单字段行的统一入口（规范正本：docs/mac-form-spec.md）。
//
//  为什么是唯一入口：此前 macOS 字段各行其是——带 label 的 TextField 直接挂
//  .macSettingsGlassField()（标签被包进框里）、把示例地址当 label、留一圈自造字号。
//  统一为：左标签（框外）+ 右控件（占满剩余宽度），对齐由 LabeledContent 负责，
//  与同表单的 Toggle / Picker 行一致；输入框外观仍只走既有唯一实现 .macSettingsGlassField()。
//
//  用法（Form / VStack 内均适用）：
//    MacFormRow(WebDAVStrings.serverName) {
//        TextField("", text: $displayName)
//            .macSettingsGlassField()
//    }
//  紧凑字段（不在 Form 行里，如搜索栏）不走本组件：TextField("", text:, prompt: Text(标签))
//  + .macSettingsGlassField() + .accessibilityLabel(标签)。
//

import SwiftUI

/// macOS 表单字段行：左侧行标签（框外，系统 .body）＋右侧占满剩余宽度的控件。
struct MacFormRow<Content: View>: View {
    private let label: String
    private let hint: String?
    private let content: () -> Content

    init(_ label: String, hint: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.hint = hint
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            LabeledContent {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(label)
            }
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
