//
//  ReplayGainSettingsView.swift
//  TingFi
//
//  ReplayGain（音量归一化）设置 UI：
//   - iOS：设置 → 音频 → 音量归一化（NavigationLink 推入，Form 布局）；
//   - macOS：设置 → 播放 → 音频 → 音量归一化（直接作为 Section 嵌进 Form）。
//
//  两端共用同一组控件 ReplayGainSettingsControls，只有外壳不同。
//  依赖从环境注入（视图层不直连 .shared，见 ViewSharedSingletonContractTests）：
//  组合根在 TingFiApp / TingFiMacApp 登记 .environment(...)。
//

import SwiftUI

/// 当前增益行文案（纯逻辑，单测见 `ReplayGainCurrentGainTextTests`）。
/// 模板（Localizable.strings 的 `replaygain_current_gain`）保留 `%.1f`，这里只把数值带符号代入，
/// 渲染结果形如「当前增益 +3.2 dB」，不会露出未代入占位符。
enum ReplayGainCurrentGainText {
    static func format(gainDB: Double, template: String) -> String {
        String(format: template.replacingOccurrences(of: "%.1f", with: "%+.1f"), gainDB)
    }
}

/// 两端共用的 ReplayGain 设置控件（Section 集合，放在 Form 内使用）。
struct ReplayGainSettingsControls: View {
    @Environment(ReplayGainManager.self) private var manager
    @Environment(ReplayGainAnalysisQueue.self) private var analysisQueue

    var body: some View {
        @Bindable var manager = manager

        Section {
            Toggle(Localized.replayGain, isOn: $manager.isEnabled)

            Picker(Localized.replayGainMode, selection: $manager.mode) {
                Text(Localized.replayGainOff).tag(ReplayGainMode.off)
                Text(Localized.replayGainTrack).tag(ReplayGainMode.track)
                Text(Localized.replayGainAlbum).tag(ReplayGainMode.album)
            }
            .disabled(!manager.isEnabled)

            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                HStack {
                    Text(Localized.replayGainPreamp)
                    Spacer()
                    Text(String(format: "%+.1f dB", manager.preampDB))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: $manager.preampDB,
                    in: ReplayGainMath.preampMinDB ... ReplayGainMath.preampMaxDB,
                    step: 0.5
                )
                .disabled(!manager.isEnabled)
            }

            Toggle(Localized.replayGainPreventClipping, isOn: $manager.preventClipping)
                .disabled(!manager.isEnabled)

            if manager.isEnabled {
                HStack {
                    Text(ReplayGainCurrentGainText.format(
                        gainDB: manager.currentTrackGainDB,
                        template: Localized.replayGainCurrentGain
                    ))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    Spacer()
                }
            }
        } header: {
            Text(Localized.replayGain)
        } footer: {
            Text(Localized.replayGainPreventClippingFooter)
        }
        .glassClearRowBackground()

        Section {
            Toggle(Localized.replayGainAnalyzeMissing, isOn: $manager.analyzeMissingTracks)

            if manager.analyzeMissingTracks {
                HStack {
                    Text(Localized.replayGainAnalysisProgress.localized(
                        with: analysisQueue.analyzedCount,
                        analysisQueue.totalCount
                    ))
                    .foregroundColor(.secondary)
                    Spacer()
                    if analysisQueue.isRunning {
                        Button(analysisQueue.isPaused
                            ? Localized.replayGainResumeAnalysis
                            : Localized.replayGainPauseAnalysis) {
                                if analysisQueue.isPaused {
                                    analysisQueue.resume()
                                } else {
                                    analysisQueue.pause()
                                }
                            }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .glassClearRowBackground()
    }
}

#if os(iOS)
    struct ReplayGainSettingsView: View {
        var body: some View {
            Form {
                ReplayGainSettingsControls()
            }
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
            .navigationTitle(Localized.replayGain)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
        }
    }
#endif
