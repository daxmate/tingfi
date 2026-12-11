//
//  SettingsAudioView.swift
//  TingFi
// target: ios-only
//
//  设置 → 音频设置（原 SettingsView 的 audioSettings + playerControls 两个 Section，
//  2026-11-12 设置页分类化迁移）。文案 / 存储字段 / 默认值 / 显示顺序与迁移前逐行一致。
//

import Foundation
import SwiftUI

struct SettingsAudioView: View {
    @State private var deleteSettings = DeleteSettings.load()

    var body: some View {
        Form {
            Section(Localized.audioSettings) {
                NavigationLink(destination: EQSettingsView()) {
                    SettingsLinkRow(
                        title: Localized.graphicEqualizer,
                        systemImage: "slider.horizontal.3",
                        tint: .blue
                    )
                }

                NavigationLink(destination: ReplayGainSettingsView()) {
                    SettingsLinkRow(
                        title: Localized.replayGain,
                        systemImage: "waveform.badge.magnifyingglass",
                        tint: .blue
                    )
                }

                VStack(alignment: .leading, spacing: DesignTokens.space8) {
                    Text(Localized.dsdPlaybackMode)
                        .font(.headline)

                    Text(Localized.dsdPlaybackModeDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Picker("", selection: $deleteSettings.dsdPlaybackMode) {
                        ForEach(DSDPlaybackMode.allCases, id: \.self) { mode in
                            VStack(alignment: .leading) {
                                Text(mode.displayName)
                                    .font(.body)
                            }
                            .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: deleteSettings.dsdPlaybackMode) { _, _ in
                        deleteSettings.save()
                    }

                    Text(deleteSettings.dsdPlaybackMode.description)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, DesignTokens.space4)
                }
                .padding(.vertical, DesignTokens.space4)
            }
            .glassClearRowBackground()

            Section(Localized.playerControls) {
                Toggle(Localized.showSleepTimerButton, isOn: $deleteSettings.showSleepTimerButton)
                    .onChange(of: deleteSettings.showSleepTimerButton) { _, _ in
                        deleteSettings.save()
                    }

                Text(Localized.showSleepTimerButtonDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Toggle(Localized.skipSilenceEnabled, isOn: $deleteSettings.skipSilenceEnabled)
                    .onChange(of: deleteSettings.skipSilenceEnabled) { _, _ in
                        deleteSettings.save()
                    }

                Text(Localized.skipSilenceEnabledDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Toggle(Localized.crossfadeEnabled, isOn: $deleteSettings.crossfadeEnabled)
                    .onChange(of: deleteSettings.crossfadeEnabled) { _, _ in
                        deleteSettings.save()
                    }

                Text(Localized.crossfadeEnabledDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)

                // 不可淡化格式明示（T6）：引擎不改，只把不支持说清楚，别让用户以为上面开关无效。
                Text(Localized.crossfadeUnsupportedFormats)
                    .font(.caption2)
                    .foregroundColor(.secondary)

                if deleteSettings.crossfadeEnabled {
                    Picker(Localized.crossfadeDuration, selection: $deleteSettings.crossfadeSeconds) {
                        ForEach(CrossfadePolicy.durationOptions, id: \.self) { seconds in
                            Text(String(format: Localized.crossfadeDurationSeconds, Int(seconds)))
                                .tag(seconds)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: deleteSettings.crossfadeSeconds) { _, _ in
                        deleteSettings.save()
                    }
                }

                // Handoff 接力播放（T12）：iPhone ↔ Mac 播放页接力；跟随系统 Handoff。
                Toggle(Localized.handoffPlaybackEnabled, isOn: $deleteSettings.handoffPlaybackEnabled)
                    .onChange(of: deleteSettings.handoffPlaybackEnabled) { _, _ in
                        deleteSettings.save()
                    }

                Text(Localized.handoffPlaybackEnabledDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .glassClearRowBackground()
        }
        // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        .navigationTitle(Localized.audioSettings)
        .navigationBarTitleDisplayMode(.inline)
        // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
        .toolbarBackground(.clear, for: .navigationBar)
        .toolbarBackground(.clear, for: .automatic)
    }
}

#Preview {
    NavigationView {
        SettingsAudioView()
    }
}
