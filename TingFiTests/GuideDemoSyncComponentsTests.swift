//
//  GuideDemoSyncComponentsTests.swift
//  TingFiTests
//
//  帮助页「同步」演示（批 D）的复用契约（2026-12-11 立，与 GuideDemoRealComponentsTests 同一范式）。
//
//  背景：演示卡不再手绘复刻同步设置页，而是把真机页的分段展示层抽到
//  SyncSettingsSections.swift，真机与演示调同一份；本文件把这条接线钉成可执行断言：
//  任何一侧改回内联 / 手绘，测试就红。
//
//  只断言「存在性与调用点」（纯读源码），不碰行为 —— 视觉仍由用户在真机验收。
//  本文件独立于 GuideDemoRealComponentsTests.swift（那个是共享文件，避免并行批次冲突）。
//

import Foundation
import Testing

@testable import TingFi

struct GuideDemoSyncComponentsTests {
    /// 仓库根：本文件位于 <repo>/TingFiTests/ 下 → 上两级
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) -> String? {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private static let realSyncView = "TingFi/Views/Utility/SyncSettingsView.swift"
    private static let realScanner = "TingFi/Views/Utility/SyncQRScannerView.swift"
    private static let sections = "TingFi/Views/Utility/SyncSettingsSections.swift"
    private static let demoPairing = "TingFi/Views/Utility/GuideDemoSyncScreens.swift"
    private static let demoMetrics = "TingFi/Views/Utility/GuideDemoSyncMetrics.swift"

    @Test("同步各分段只在 SyncSettingsSections.swift 里定义（真机与演示共用同一份）")
    func sectionsLiveInSharedFile() {
        guard let shared = source(Self.sections) else {
            Issue.record("SyncSettingsSections.swift 读取失败（fail-closed）")
            return
        }
        let components = [
            "struct SyncPassiveSectionContent",
            "struct SyncDataSummaryRows",
            "struct SyncEntityBreakdownRows",
            "struct SyncLocalDeviceSectionContent",
            "struct SyncHostsSection",
            "struct SyncAddHostSection",
            "struct SyncScanHintSection",
        ]
        for component in components {
            #expect(shared.contains(component), "共用分段组件缺失：\(component)")
        }
    }

    @Test("真机同步设置页调用共用分段组件（不再内联行版式）")
    func realSyncPageUsesSections() {
        guard let real = source(Self.realSyncView) else {
            Issue.record("SyncSettingsView.swift 读取失败（fail-closed）")
            return
        }
        let components = [
            "SyncPassiveSectionContent(",
            "SyncDataSummaryRows(",
            "SyncEntityBreakdownRows(",
            "SyncLocalDeviceSectionContent(",
            "SyncHostsSection(",
            "SyncAddHostSection(",
        ]
        for component in components {
            #expect(real.contains(component), "真机同步页没调用 \(component)（版式又内联了）")
        }
        #expect(
            !real.contains("LabeledContent(row.labelKey.localized)"),
            "真机同步页又内联手写行版式（应交给 SyncSettingsSections.swift）"
        )
    }

    @Test("演示同步页调用同一批真机组件（不再手绘同步页）")
    func demoSyncPageUsesSections() {
        guard let demo = source(Self.demoPairing) else {
            Issue.record("GuideDemoSyncScreens.swift 读取失败（fail-closed）")
            return
        }
        let components = [
            "DemoPhoneCanvas",
            "SyncPassiveSectionContent(",
            "SyncDataSummaryRows(",
            "SyncEntityBreakdownRows(",
            "SyncLocalDeviceSectionContent(",
            "SyncHostsSection(",
            "SyncAddHostSection(",
            "SyncScanHintSection(",
            "SyncPairConfirmCardView(",
            "SyncPairOutcomeView(",
            "SyncConnectProgressView(",
        ]
        for component in components {
            #expect(demo.contains(component), "演示同步页没调用真机组件 \(component)（手绘会跟真机漂移）")
        }
        #expect(
            demo.contains(".allowsHitTesting(false)"),
            "画布必须整体 allowsHitTesting(false)：点按由外壳按坐标判定"
        )
    }

    @Test("演示同步页不再出现手绘卡片 / 导航条 / 旧行构造")
    func demoNoLongerHandDraws() {
        guard let demo = source(Self.demoPairing) else {
            Issue.record("GuideDemoSyncScreens.swift 读取失败（fail-closed）")
            return
        }
        let banned = [
            "GuideDemoCategoryRow(",
            "GuideDemoCardBackground(",
            "GuideDemoSectionHeader(",
            "GuideDemoNavBar(",
            "GuideDemoPageBackground(",
            "GuideDemoUI.",
        ]
        for legacy in banned {
            #expect(!demo.contains(legacy), "演示同步页又用回手绘组件 \(legacy)")
        }
    }

    @Test("演示不注入真实同步依赖（不得构造中心 / 身份 / 设备库）")
    func demoDoesNotInjectRealDependencies() {
        guard let demo = source(Self.demoPairing) else {
            Issue.record("GuideDemoSyncScreens.swift 读取失败（fail-closed）")
            return
        }
        let banned = [
            "IOSPassiveSyncCenter",
            "SyncIdentityStore",
            "DeviceStore",
            "AppServices",
            "AppCoordinator",
            "passiveSync",
        ]
        for legacy in banned {
            #expect(!demo.contains(legacy), "演示同步页注入了真实依赖 \(legacy)（会建身份 / 起网络监听）")
        }
    }

    @Test("扫码提示行：真机扫码页与演示共用 SyncScanHintSection")
    func scannerSharesHintSection() {
        guard let scanner = source(Self.realScanner) else {
            Issue.record("SyncQRScannerView.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            scanner.contains("SyncScanHintSection("),
            "真机扫码页没调用 SyncScanHintSection（提示行又内联了）"
        )
        #expect(
            scanner.contains("struct SyncConnectProgressView"),
            "等待批准卡片应为共用组件（演示复用）"
        )
    }

    @Test("命中几何与绘制同源：演示只从 GuideDemoSyncMetrics 取矩形")
    func demoMetricsAreSingleSource() {
        guard let demo = source(Self.demoPairing) else {
            Issue.record("GuideDemoSyncScreens.swift 读取失败（fail-closed）")
            return
        }
        guard let metrics = source(Self.demoMetrics) else {
            Issue.record("GuideDemoSyncMetrics.swift 读取失败（fail-closed）")
            return
        }
        #expect(demo.contains("DemoSyncMetrics."), "演示页没读 GuideDemoSyncMetrics（几何会各写一套）")
        #expect(
            metrics.contains("static func dataRowIndex(atScreen"),
            "命中判定必须由 GuideDemoSyncMetrics 提供（与排版同一份 rect）"
        )
        #expect(
            metrics.contains("static func settingsPage"),
            "同步页排版必须由 GuideDemoSyncMetrics 提供"
        )
    }
}
