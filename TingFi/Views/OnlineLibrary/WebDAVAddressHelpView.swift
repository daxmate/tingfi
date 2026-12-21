//
//  WebDAVAddressHelpView.swift
//  TingFi
//
//  网络曲库 · 服务器地址填写说明（2026-12-21）。
//  仅承载内容；呈现点（popover / sheet）由 WebDAVServerEditorView 走统一玻璃入口。
//

import SwiftUI

struct WebDAVAddressHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            HStack(spacing: DesignTokens.space8) {
                Text(WebDAVStrings.addressHelpTitle)
                    .font(.headline)
                Spacer()
                Button(WebDAVStrings.addressHelpClose) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.space12) {
                    helpItem(systemImage: "network", text: WebDAVStrings.addressHelpIntro)
                    helpItem(systemImage: "number.circle", text: WebDAVStrings.addressHelpPorts)
                    helpItem(systemImage: "folder", text: WebDAVStrings.addressHelpPath)
                    helpItem(systemImage: "lock", text: WebDAVStrings.addressHelpTransport)
                    helpItem(systemImage: "externaldrive.connected.to.line.below", text: WebDAVStrings.addressHelpNAS)
                    helpItem(systemImage: "terminal", text: WebDAVStrings.addressHelpSelfTest)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.space16)
        #if os(macOS)
            // 弹出层按固定尺寸展示（ScrollView 在 popover 中需要明确高度）
            .frame(width: 420, height: 440)
        #else
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // iOS 用统一入口的 .sheet 呈现；至少给 medium 高度，长说明可上拉。
            .presentationDetents([.medium, .large])
        #endif
    }

    private func helpItem(systemImage: String, text: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space8) {
            Image(systemName: systemImage)
                .foregroundColor(.accentColor)
                .frame(width: DesignTokens.space20)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
