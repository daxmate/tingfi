//
//  GuideDemoSettingsComponentsTests.swift
//  TingFiTests
//
//  帮助页演示「设置 / EQ / 外观」复用真组件契约（2026-12-11 批 C 立）。
//
//  背景：演示卡不再手绘复刻 App 界面，改为 393×852 真机画布 + 真组件；
//  本文件把「真机与演示调同一份」钉成可执行断言，任何一侧改回手绘 / 内联就红。
//
//  只断言「存在性与调用点」（纯读源码），不碰行为 —— 视觉仍由用户在真机验收。
//

import Foundation
import Testing

@testable import TingFi

struct GuideDemoSettingsComponentsTests {
    /// 仓库根：本文件位于 <repo>/TingFiTests/ 下 → 上两级
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let demoScreens = "TingFi/Views/Utility/GuideDemoSettingsScreens.swift"
    private static let demoFlow = "TingFi/Views/Utility/GuideDemoFlow+Settings.swift"

    /// 读仓库内源码（fail-closed：文件不在 / 读不出 → nil，调用方报红）
    private func source(_ relativePath: String) -> String? {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    @Test("设置分类行只有一份：真机 SettingsView 与演示都调 SettingsCategoryRow")
    func settingsCategoryRowShared() {
        guard let rowContent = source("TingFi/Views/Utility/Settings/SettingsRowContent.swift"),
              let settings = source("TingFi/Views/Utility/SettingsView.swift"),
              let demo = source(Self.demoScreens)
        else {
            Issue.record("设置分类行相关源码读取失败（fail-closed）")
            return
        }
        #expect(rowContent.contains("struct SettingsCategoryRow"), "SettingsCategoryRow 应定义在 SettingsRowContent.swift")
        #expect(settings.contains("SettingsCategoryRow("), "SettingsView 没调用 SettingsCategoryRow（行组件又内联了）")
        #expect(demo.contains("SettingsCategoryRow("), "演示设置根没调用真机分类行 SettingsCategoryRow")
        #expect(!settings.contains("private struct SettingsCategoryRow"), "SettingsView 里又出现了私有副本（应只留一份）")
        #expect(!demo.contains("GuideDemoCategoryRow("), "演示又用回手绘分类行 GuideDemoCategoryRow")
    }

    @Test("音频页入口行共用 SettingsLinkRow（演示不再手绘图标 + 标题）")
    func settingsLinkRowShared() {
        guard let audio = source("TingFi/Views/Utility/Settings/SettingsAudioView.swift"),
              let demo = source(Self.demoScreens)
        else {
            Issue.record("SettingsAudioView / 演示源码读取失败（fail-closed）")
            return
        }
        #expect(audio.contains("SettingsLinkRow("), "SettingsAudioView 没调用 SettingsLinkRow")
        #expect(demo.contains("SettingsLinkRow("), "演示音频页没调用 SettingsLinkRow")
    }

    @Test("EQ 预设 chip 网格共用 EQPresetChipGrid（含自定义 chip）")
    func eqPresetGridShared() {
        guard let eq = source("TingFi/Views/Utility/EQSettingsView.swift"),
              let demo = source(Self.demoScreens)
        else {
            Issue.record("EQSettingsView / 演示源码读取失败（fail-closed）")
            return
        }
        #expect(eq.contains("EQPresetChipGrid("), "EQSettingsView 没调用 EQPresetChipGrid（网格又内联了）")
        #expect(demo.contains("EQPresetChipGrid("), "演示 EQ 页没调用 EQPresetChipGrid")
        #expect(demo.contains("EQGlobalGainRow("), "演示 EQ 页没调用全局增益行 EQGlobalGainRow")
    }

    @Test("自定义 10 段编辑器共用 EQGraphicBandsSection")
    func graphicBandsShared() {
        guard let editor = source("TingFi/Views/Utility/GraphicEQ10BandEditorView.swift"),
              let demo = source(Self.demoScreens)
        else {
            Issue.record("GraphicEQ10BandEditorView / 演示源码读取失败（fail-closed）")
            return
        }
        #expect(editor.contains("EQGraphicBandsSection("), "真机 10 段编辑器没调用 EQGraphicBandsSection")
        #expect(demo.contains("EQGraphicBandsSection("), "演示自定义页没调用 EQGraphicBandsSection")
    }

    @Test("外观段共用 AppearanceSectionContent（深色靠演示自己的 colorScheme 状态）")
    func appearanceSectionShared() {
        guard let appearance = source("TingFi/Views/Utility/Settings/SettingsAppearanceView.swift"),
              let demo = source(Self.demoScreens)
        else {
            Issue.record("SettingsAppearanceView / 演示源码读取失败（fail-closed）")
            return
        }
        #expect(appearance.contains("AppearanceSectionContent("), "SettingsAppearanceView 没调用 AppearanceSectionContent")
        #expect(demo.contains("AppearanceSectionContent("), "演示外观页没调用 AppearanceSectionContent")
        #expect(demo.contains("environment(\\.colorScheme"), "演示外观页应用画布自己的 colorScheme 状态翻色")
        #expect(!demo.contains("AppearanceResolver"), "演示不得调用真实 AppearanceResolver（会翻整机窗口）")
    }

    @Test("演示设置族不再出现手绘界面件，也不注入真实依赖")
    func demoScreenHasNoHandDrawnChrome() {
        guard let demo = source(Self.demoScreens) else {
            Issue.record("演示设置页源码读取失败（fail-closed）")
            return
        }
        let removed = [
            "GuideDemoNavBar(",
            "GuideDemoCardBackground(",
            "GuideDemoPageBackground(",
            "GuideDemoCategoryRow(",
            "GuideDemoToggle(",
            "GuideDemoSectionHeader(",
        ]
        for symbol in removed {
            #expect(!demo.contains(symbol), "演示设置页又出现手绘件 \(symbol)")
        }
        let forbidden = ["EQManager.self", "PlayerEngine.self", "AppServices.self", "AppCoordinator.self"]
        for symbol in forbidden {
            #expect(!demo.contains(symbol), "演示不得注入真实依赖 \(symbol)")
        }
    }

    @Test("设置族命中判定走真机 pt（外壳入口换算一次）")
    func hitTestsUseCanvasPoints() {
        guard let flow = source(Self.demoFlow) else {
            Issue.record("GuideDemoFlow+Settings.swift 读取失败（fail-closed）")
            return
        }
        #expect(flow.contains("DemoPhoneMetrics.canvasPoint("), "命中判定没有换算到真机 pt")
        #expect(flow.contains("GuideDemoSettingsLayout.eqGainSliderRow"), "1 kHz 滑杆命中区没走画布几何")
        #expect(!flow.contains("GuideDemoSettingsMetrics.eqGainSliderRow"), "旧的沙盒滑杆命中区还在用")
    }
}
