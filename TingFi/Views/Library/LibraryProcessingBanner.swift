//
//  LibraryProcessingBanner.swift
//  TingFi
//
// target: ios-only（媒体库顶部「正在处理」横幅；真机 LibraryView 与帮助页演示共用）
//
//  2026-12-11 从 LibraryView.body 原样拆出（视觉逐行搬运，文案改成参数）。
//  动机：帮助页「导入文件」演示要展示同一条横幅，不能再手绘一份。
//  文案由调用方拼（真机 "\(Localized.processing): \(libraryIndexer.currentlyProcessing)"），
//  本组件只管版式：ProgressView 0.6 / 12×12 + caption2 强调色文字 + 5% 强调色底。
//
//  同族文件：Views/Library/LibraryView.swift（真机宿主）
//

import SwiftUI

/// 媒体库顶部处理中横幅（真机与演示同一份版式）。
struct LibraryProcessingBanner: View {
    /// 已本地化的完整文案（真机 = "处理中: 文件名"）
    let text: String

    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        HStack(spacing: DesignTokens.space8) {
            ProgressView()
                .scaleEffect(0.6)
                .frame(width: 12, height: 12)

            Text(text)
                .font(.caption2)
                .foregroundColor(accentColor)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space6)
        .background(accentColor.opacity(0.05))
    }
}
