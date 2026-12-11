//
//  GuideDemoLibraryComponentsTests.swift
//  TingFiTests
//
//  帮助页演示「媒体库 / 导入」复用真组件契约（2026-12-11 批 B 立）。
//
//  背景：演示卡原先手绘复刻 App 界面（SongMiniRow / 手绘卡片 / 手绘 toast），
//  真机一改版式演示就漂移。改为「真机 393×852 排版 + 整体缩放」后，演示与真机必须
//  **调用同一份组件**；本文件把这条接线钉成可执行断言（纯读源码，不碰行为）。
//
//  与 GuideDemoRealComponentsTests 分开成文件：那个是首屏（迷你条 / 首页）的共享契约，
//  并行批次各自新增测试文件，避免同文件冲突。
//

import Foundation
import Testing

@testable import TingFi

struct GuideDemoLibraryComponentsTests {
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

    private static let demoLibrary = "TingFi/Views/Utility/GuideDemoLibraryScreens.swift"

    @Test("智能歌单卡：真机卡与演示都调 SmartPlaylistCardContent（同一份版式）")
    func smartCardSharesContent() {
        guard let real = source("TingFi/Views/Playlists/SmartPlaylistCardView.swift"),
              let demo = source(Self.demoLibrary)
        else {
            Issue.record("SmartPlaylistCardView.swift / GuideDemoLibraryScreens.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            real.contains("SmartPlaylistCardContent("),
            "真机智能卡没调用 SmartPlaylistCardContent（版式又内联了，演示无法复用）"
        )
        #expect(
            demo.contains("SmartPlaylistCardContent("),
            "演示播放列表页没调用真机智能卡内容组件（改回手绘？两边会再次漂移）"
        )
    }

    @Test("曲目行：真机两种行与演示（详情 + 导入列表）都调 TrackRowLabel")
    func trackRowSharesLabel() {
        guard let trackRow = source("TingFi/Views/Player/TrackRowView.swift"),
              let playlistRow = source("TingFi/Views/Playlists/PlaylistTrackRowView.swift"),
              let demo = source(Self.demoLibrary)
        else {
            Issue.record("TrackRowView / PlaylistTrackRowView / GuideDemoLibraryScreens 读取失败（fail-closed）")
            return
        }
        #expect(
            trackRow.contains("TrackRowLabel("),
            "TrackRowView 没调用 TrackRowLabel（行内容又内联了）"
        )
        #expect(
            playlistRow.contains("TrackRowLabel("),
            "PlaylistTrackRowView 没调用 TrackRowLabel（行内容又内联了）"
        )
        // 详情页与导入后的列表行各一处
        let demoCalls = demo.components(separatedBy: "TrackRowLabel(").count - 1
        #expect(
            demoCalls >= 2,
            "演示侧 TrackRowLabel 调用点不足 2 处（详情列表 / 导入后新增行都必须是真机行组件）"
        )
    }

    @Test("导入：真机与演示共用空态叶子 / 处理中横幅 / 反馈 toast")
    func importSharesRealComponents() {
        guard let library = source("TingFi/Views/Library/LibraryView.swift"),
              let feedback = source("TingFi/Views/Shared/ActionFeedback.swift"),
              let demo = source(Self.demoLibrary)
        else {
            Issue.record("LibraryView / ActionFeedback / GuideDemoLibraryScreens 读取失败（fail-closed）")
            return
        }
        #expect(
            library.contains("LibraryEmptyStateView("),
            "LibraryView 没调用 LibraryEmptyStateView（空态又内联了）"
        )
        #expect(
            demo.contains("LibraryEmptyStateView("),
            "演示导入页没复用真机空态 LibraryEmptyStateView"
        )
        #expect(
            library.contains("LibraryProcessingBanner("),
            "LibraryView 没调用 LibraryProcessingBanner（横幅又内联了）"
        )
        #expect(
            demo.contains("LibraryProcessingBanner("),
            "演示导入页没复用真机处理中横幅"
        )
        #expect(
            feedback.contains("struct ActionFeedbackToastContent"),
            "ActionFeedback 里没有可复用的 ActionFeedbackToastContent（又被 private 包回去了？）"
        )
        #expect(
            demo.contains("ActionFeedbackToastContent("),
            "演示导入结果没复用真机 toast 本体"
        )
    }

    @Test("演示改用 393×852 真机画布，且不再手绘这些旧组件")
    func demoUsesCanvasAndDropsHandDrawn() {
        guard let demo = source(Self.demoLibrary),
              let flow = source("TingFi/Views/Utility/GuideDemoFlow+Library.swift")
        else {
            Issue.record("GuideDemoLibraryScreens / GuideDemoFlow+Library 读取失败（fail-closed）")
            return
        }
        #expect(
            demo.contains("DemoPhoneCanvas"),
            "演示页没走 DemoPhoneCanvas（内容必须按真机 393×852 排版后整体缩放）"
        )
        let handDrawn = [
            "SongMiniRow(",
            "GuideDemoHomeRow(",
            "GuideDemoNavBar(",
            "GuideDemoToastView(",
            "GuideDemoSectionHeader(",
            "GuideDemoCardBackground(",
        ]
        for symbol in handDrawn {
            #expect(
                !demo.contains(symbol),
                "演示页又用回手绘组件 \(symbol)（2026-12-11 已改为复用真机组件）"
            )
        }
        #expect(
            flow.contains("DemoPhoneMetrics.canvasPoint("),
            "命中判定没在入口换算成真机 pt（沙盒坐标直接查真机命中表会全错）"
        )
    }
}
