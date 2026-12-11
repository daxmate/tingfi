//
//  EQSettingsView.swift
//  TingFi
//
//  Graphic equalizer settings and management UI
//

import SwiftUI

struct EQSettingsView: View {
    @Environment(EQManager.self) private var eqManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var appAccentColor

    @State private var showingImport = false
    @State private var showingCreateManual = false
    @State private var showingEditManual = false
    @State private var showingCustomEQ = false
    /// 删除/导出失败提示（原实现只 print 无用户反馈）
    @State private var actionError: String?

    var body: some View {
        NavigationView {
            formContent
        }
    }

    private var formContent: some View {
        @Bindable var eqManager = eqManager
        return Form {
            // EQ Enable/Disable
            Section {
                Toggle(Localized.enableEqualizer, isOn: $eqManager.isEnabled)
                    .tint(appAccentColor)
            } footer: {
                Text(Localized.enableDisableEqDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .glassClearRowBackground()

            // Common Presets (常用预设)
            Section(Localized.presetCommon) {
                EQPresetChipGrid(
                    presets: EQPresetChipGrid.builtinPresets,
                    selectedKey: eqManager.activeBuiltinKey,
                    accentColor: appAccentColor,
                    onSelect: selectPreset
                )
            }
            .glassClearRowBackground()
            Section(Localized.manualEQPresets) {
                if eqManager.availablePresets.contains(where: { $0.presetType == .manual }) {
                    ForEach(eqManager.availablePresets.filter { $0.presetType == .manual }) { preset in
                        EQPresetRowLabel(
                            name: preset.name,
                            subtitle: Localized.eqManualParametric,
                            subtitleColor: .green,
                            isSelected: eqManager.currentPreset?.id == preset.id,
                            accentColor: appAccentColor,
                            checkmarkSize: DesignTokens.font20
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            eqManager.activatePreset(preset)
                            showingEditManual = true
                        }
                        .swipeActions(edge: .trailing) {
                            Button(Localized.eqDelete, role: .destructive) {
                                deletePreset(preset)
                            }

                            Button(Localized.eqEdit) {
                                eqManager.activatePreset(preset)
                                showingEditManual = true
                            }
                            .tint(.green)

                            Button(Localized.eqExport) {
                                exportPreset(preset)
                            }
                            .tint(appAccentColor)
                        }
                    }
                } else {
                    EQPresetEmptyState(
                        title: Localized.noManualPresetsCreated,
                        description: Localized.createManualEQDescription
                    )
                }

                Button(Localized.eqCreateManual) {
                    showingCreateManual = true
                }
                .foregroundColor(.green)
            }
            .glassClearRowBackground()

            // Imported GraphicEQ Presets
            Section(Localized.importedPresets) {
                if eqManager.availablePresets.contains(where: { $0.presetType == .imported }) {
                    ForEach(eqManager.availablePresets.filter { $0.presetType == .imported }) { preset in
                        EQPresetRowLabel(
                            name: preset.name,
                            subtitle: Localized.importedGraphicEQ,
                            subtitleColor: appAccentColor,
                            isSelected: eqManager.currentPreset?.id == preset.id,
                            accentColor: appAccentColor,
                            checkmarkSize: DesignTokens.font20
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            eqManager.activatePreset(preset)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(Localized.eqDelete, role: .destructive) {
                                deletePreset(preset)
                            }

                            Button(Localized.eqExport) {
                                exportPreset(preset)
                            }
                            .tint(appAccentColor)
                        }
                    }
                } else {
                    EQPresetEmptyState(
                        title: Localized.noPresetsImported,
                        description: Localized.importGraphicEQDescription
                    )
                }

                Button(Localized.importGraphicEQFile) {
                    showingImport = true
                }
                .foregroundColor(appAccentColor)
            }
            .glassClearRowBackground()

            // Global Gain (only show when EQ is enabled)
            if eqManager.isEnabled {
                Section {
                    EQGlobalGainRow(gain: $eqManager.globalGain, accentColor: appAccentColor)
                } header: {
                    Text(Localized.globalSettings)
                } footer: {
                    Text(Localized.globalGainDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .glassClearRowBackground()
            }

            // Info Section
            Section(Localized.aboutGraphicEQFormat) {
                EQFormatInfoContent(
                    title: Localized.importGraphicEQFormatDescription,
                    description: Localized.frequencyGainPairDescription,
                    codeBackground: Color(.systemGray6)
                )
            }
            .glassClearRowBackground()
        }
        // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        .navigationTitle(Localized.equalizer)
        .navigationBarTitleDisplayMode(.inline)
        // 真透明导航栏（与设置页同款：背景让路给封面玻璃）
        .toolbarBackground(.clear, for: .navigationBar)
        .toolbarBackground(.clear, for: .automatic)
        .sheet(isPresented: $showingImport) {
            GraphicEQImportView()
        }
        .sheet(isPresented: $showingCreateManual) {
            CreateManualEQView()
        }
        .sheet(isPresented: $showingEditManual) {
            if let preset = eqManager.currentPreset, preset.presetType == .manual {
                ManualEQEditorView(preset: preset)
            }
        }
        .sheet(isPresented: $showingCustomEQ) {
            GraphicEQ10BandEditorView()
        }
        .alert(Localized.eqError, isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button(Localized.done, role: .cancel) { }
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Helper Methods

    /// 预设 chip 点选：自定义 → 打开 10 段编辑 sheet；其余 → 激活内置预设。
    private func selectPreset(_ key: String) {
        if key == BuiltinEQPresets.customKey {
            showingCustomEQ = true
        } else {
            eqManager.applyBuiltinPreset(key)
        }
    }

    private func deletePreset(_ preset: EQPreset) {
        Task {
            do {
                try await eqManager.deletePreset(preset)
            } catch {
                AppLog.error(.ui, "❌ \(Localized.failedToDelete): \(error)")
                await MainActor.run {
                    actionError = Localized.failedToDelete
                }
            }
        }
    }

    private func exportPreset(_ preset: EQPreset) {
        Task {
            do {
                let graphicEQString = try await eqManager.exportPreset(preset)
                await MainActor.run {
                    let activityVC = UIActivityViewController(activityItems: [graphicEQString], applicationActivities: nil)
                    if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                       let rootViewController = windowScene.windows.first?.rootViewController {
                        rootViewController.present(activityVC, animated: true)
                    }
                }
            } catch {
                AppLog.error(.ui, "❌ \(Localized.failedToExport): \(error)")
                await MainActor.run {
                    actionError = Localized.failedToExport
                }
            }
        }
    }
}
