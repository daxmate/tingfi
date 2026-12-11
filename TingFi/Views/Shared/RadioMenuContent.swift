//
//  RadioMenuContent.swift
//  TingFi
//
//  T13 种子电台：菜单内容的**唯一实现**（iOS 曲目菜单 / 播放页「…」/ macOS 曲目右键 /
//  macOS 播放页工具排共用）。契约测试守护「只有一个地方拼电台菜单项」。
//
//  入口视图只负责摆放，不重复写按钮文案与动作。
//

import SwiftUI

/// 「以这首歌开始电台」+ 电台进行中的三个微调 / 结束动作。
struct RadioMenuContent: View {
    @Environment(RadioController.self) private var radio

    let track: Track

    var body: some View {
        Button {
            Task { await radio.startRadio(trackStableId: track.stableId) }
        } label: {
            Label("radio_start".localized, systemImage: "dot.radiowaves.left.and.right")
        }
        .disabled(radio.isWorking)

        if radio.isActive {
            Divider()
            Text(activeModeKey.localized)
                .font(.caption)
            Button {
                Task { await radio.setMode(.moreLike) }
            } label: {
                Label("radio_more_like".localized, systemImage: "wand.and.stars")
            }
            Button {
                Task { await radio.setMode(.moreObscure) }
            } label: {
                Label("radio_more_obscure".localized, systemImage: "moon.stars")
            }
            Button(role: .destructive) {
                radio.endRadio()
            } label: {
                Label("radio_end".localized, systemImage: "stop.circle")
            }
        }
    }

    private var activeModeKey: String {
        guard let mode = radio.mode else { return "radio_active" }
        switch mode {
        case .moreLike: return "radio_mode_more_like"
        case .moreObscure: return "radio_mode_more_obscure"
        case .standard: return "radio_active"
        }
    }
}

/// 电台进行中的小标识（播放页标题旁 / 菜单里可用）。
struct RadioBadge: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        if radio.isActive {
            HStack(spacing: DesignTokens.space4) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.caption2)
                Text("radio_active".localized)
                    .font(.caption2)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, DesignTokens.space6)
            .padding(.vertical, DesignTokens.space2)
            .background(.quaternary, in: Capsule())
            .accessibilityLabel("radio_active".localized)
        }
    }
}
