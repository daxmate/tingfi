//
//  GuideDemoRealComponentsTests.swift
//  TingFiTests
//
//  帮助页演示「复用真组件」契约（2026-12-10 立）。
//
//  背景：演示卡原先手绘复刻 App 界面（DemoMiniPlayerBar / GuideDemoHomeRow），
//  真机一改版式，演示就慢慢漂移。方案改成「真机 393×852 排版 + 整体缩放」后，
//  演示与真机必须**调用同一份组件**；本文件把这条接线钉成可执行断言：
//  任何一侧改回手绘 / 内联，测试就红。
//
//  只断言「存在性与调用点」（纯读源码），不碰行为 —— 视觉仍由用户在真机验收。
//

import Foundation
import Testing

@testable import TingFi

struct GuideDemoRealComponentsTests {
    /// 仓库根：本文件位于 <repo>/TingFiTests/ 下 → 上两级
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// 读仓库内源码（fail-closed：文件不在 / 读不出 → nil，调用方报红）
    private func source(_ relativePath: String) -> String? {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    @Test("演示首页画布调用真组件（迷你条 + 分区行），不再手绘 GuideDemoHomeRow")
    func demoHomeUsesRealComponents() {
        guard let demo = source("TingFi/Views/Utility/GuideDemoMiniPlayer.swift") else {
            Issue.record("GuideDemoMiniPlayer.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            demo.contains("MiniPlayerBarContent("),
            "演示画布没调用真机迷你条 MiniPlayerBarContent（改回手绘？真机与演示会再次漂移）"
        )
        #expect(
            demo.contains("LibrarySectionRowView("),
            "演示首页没调用真机分区行 LibrarySectionRowView（手绘行会跟真机版式脱节）"
        )
        #expect(
            !demo.contains("GuideDemoHomeRow("),
            "演示首页又用回手绘行 GuideDemoHomeRow（2026-12-10 已改为复用真组件）"
        )
    }

    @Test("真机迷你播放条与演示共用 MiniPlayerBarContent（同一份版式）")
    func miniPlayerSharesBarContent() {
        guard let overlays = source("TingFi/Views/Player/PlayerOverlays.swift") else {
            Issue.record("PlayerOverlays.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            overlays.contains("MiniPlayerBarContent("),
            "MiniPlayerView 没调用 MiniPlayerBarContent（真机与演示不再共用版式）"
        )
    }

    @Test("真机媒体库首页调用 LibraryHomeHeaderView（演示复用同一份标题行）")
    func libraryHomeUsesHeaderView() {
        guard let library = source("TingFi/Views/Library/LibraryView.swift") else {
            Issue.record("LibraryView.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            library.contains("LibraryHomeHeaderView("),
            "LibraryView 没调用 LibraryHomeHeaderView（标题行又内联了，演示无法复用）"
        )
    }
}
