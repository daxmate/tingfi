//
//  GuideDemoPlayerComponentsTests.swift
//  TingFiTests
//
//  帮助页演示「播放壳复用真组件」契约（2026-12-11，批 A1：artworkSwipe / expandControls / orderModes）。
//
//  背景：播放页演示原先在 GuideDemoPlayer 里手绘封面/标题/三键/进度/四键，真机一改版式就漂移。
//  现在真机把「长什么样」抽成 PlayerArtworkTile / PlayerTitleBlock / PlayerMiniLyricsContent /
//  PlayerProgressContent / PlayerTransportRow / PlayerToolRow，演示按 393×852 画布调同一份。
//  本文件把这条接线钉成可执行断言：任何一侧改回手绘 / 内联，测试就红。
//
//  只断言「存在性与调用点」（纯读源码），不碰行为 —— 视觉仍由用户在真机验收。
//

import Foundation
import Testing

@testable import TingFi

struct GuideDemoPlayerComponentsTests {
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

    private func exists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(
            atPath: Self.repoRoot.appendingPathComponent(relativePath).path
        )
    }

    // MARK: - 真机侧调用点

    @Test("真机封面区调用 PlayerArtworkTile（当前 / 相邻封面同一块）")
    func playerArtworkUsesTile() {
        guard let artwork = source("TingFi/Views/Player/PlayerView+Artwork.swift") else {
            Issue.record("PlayerView+Artwork.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            artwork.contains("PlayerArtworkTile("),
            "封面区没调用 PlayerArtworkTile（改回内联灰底/裁切？演示会与真机再次漂移）"
        )
        #expect(
            !artwork.contains("UIScreen.main.bounds.width"),
            "封面区又直接读 UIScreen 宽度（应改由调用方传 containerWidth，演示才能复用同一份几何）"
        )
    }

    @Test("真机标题区调用 PlayerTitleBlock")
    func playerTitleUsesBlock() {
        guard let title = source("TingFi/Views/Player/PlayerView+TitleAndLyrics.swift") else {
            Issue.record("PlayerView+TitleAndLyrics.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            title.contains("PlayerTitleBlock("),
            "标题区没调用 PlayerTitleBlock（标题/歌手/右侧三键又内联了）"
        )
    }

    @Test("真机小歌词窗调用 PlayerMiniLyricsContent")
    func playerMiniLyricsUsesContent() {
        guard let overlays = source("TingFi/Views/Player/PlayerOverlays.swift") else {
            Issue.record("PlayerOverlays.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            overlays.contains("PlayerMiniLyricsContent("),
            "小歌词窗没调用 PlayerMiniLyricsContent（三行渲染又内联了）"
        )
    }

    @Test("真机控制区调用 PlayerTransportRow + PlayerToolRow（顺序键在内）")
    func playerControlsUseSharedRows() {
        guard let controls = source("TingFi/Views/Player/CollapsiblePlayerControls.swift") else {
            Issue.record("CollapsiblePlayerControls.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            controls.contains("PlayerTransportRow("),
            "三键行没调用 PlayerTransportRow（56/72/56 版式又内联了）"
        )
        #expect(
            controls.contains("PlayerToolRow("),
            "展开四键行没调用 PlayerToolRow（顺序键在工具行里）"
        )
    }

    @Test("真机进度区调用 PlayerProgressContent")
    func playerProgressUsesContent() {
        guard let progress = source("TingFi/Views/Player/PlayerProgressViews.swift") else {
            Issue.record("PlayerProgressViews.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            progress.contains("PlayerProgressContent("),
            "进度区没调用 PlayerProgressContent（进度条/时间行又内联了）"
        )
        #expect(
            progress.contains("PlayerProgressTrack("),
            "可拖动进度条没复用 PlayerProgressTrack（条本体应只有一份绘制）"
        )
    }

    // MARK: - 演示侧调用点（同一份组件）

    @Test("演示播放卡调用真机播放壳组件（封面/标题/歌词/进度/三键/四键）")
    func demoPlayerUsesRealComponents() {
        guard let demo = source("TingFi/Views/Utility/GuideDemoPlayer.swift") else {
            Issue.record("GuideDemoPlayer.swift 读取失败（fail-closed）")
            return
        }
        let required = [
            "PlayerArtworkTile(",
            "PlayerTitleBlock(",
            "PlayerMiniLyricsContent(",
            "PlayerProgressContent(",
            "PlayerTransportRow(",
            "PlayerToolRow(",
        ]
        for call in required {
            #expect(demo.contains(call), "演示播放卡没调用 \(call)（真机与演示不再共用版式）")
        }
        #expect(
            demo.contains("DemoPhoneCanvas"),
            "演示播放页必须按真机 393×852 画布排版（DemoPhoneCanvas），不能回到手绘缩放尺寸"
        )
    }

    @Test("演示播放卡不再手绘封面框/控制行")
    func demoPlayerHasNoHandDrawnChrome() {
        guard let demo = source("TingFi/Views/Utility/GuideDemoPlayer.swift") else {
            Issue.record("GuideDemoPlayer.swift 读取失败（fail-closed）")
            return
        }
        #expect(!demo.contains("DemoCoverFrame"), "演示又出现手绘封面框 DemoCoverFrame（已被 PlayerArtworkTile 取代）")
        #expect(!demo.contains("DemoPlayerToolRow("), "演示又出现手绘四键行 DemoPlayerToolRow（已并入 PlayerToolRow）")
        #expect(!demo.contains("private func controlIcon("), "演示又手绘三键图标（应走 PlayerTransportRow）")
        #expect(!exists("TingFi/Views/Utility/GuideDemoPlayerPanel.swift"), "手绘四键行文件 GuideDemoPlayerPanel.swift 应已删除")
    }

    // MARK: - 命中表口径

    @Test("播放页命中表用真机 pt，入口一次换算")
    func demoHitMapUsesCanvasPoints() {
        guard let state = source("TingFi/Views/Utility/GuideDemoState.swift"),
              let demo = source("TingFi/Views/Utility/GuideDemoPlayer.swift") else {
            Issue.record("GuideDemoState.swift / GuideDemoPlayer.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            state.contains("DemoPhoneMetrics.canvasPoint("),
            "播放页命中判定没有把沙盒坐标换算成真机 pt（入口 canvasPoint）"
        )
        #expect(
            !state.contains("DemoPhoneMetrics.coverRect"),
            "还在用旧沙盒封面命中区 DemoPhoneMetrics.coverRect（应走 DemoPlayerChrome）"
        )
        #expect(
            !state.contains("DemoPhoneMetrics.miniLyricsRect"),
            "还在用旧沙盒小歌词命中区 DemoPhoneMetrics.miniLyricsRect"
        )
        #expect(
            !state.contains("DemoPhoneMetrics.controlZone"),
            "还在用旧沙盒控制区 DemoPhoneMetrics.controlZone"
        )
        #expect(
            demo.contains("enum DemoPlayerChrome"),
            "播放页命中表 DemoPlayerChrome 不见了（命中区应与画布内真组件同源）"
        )
        #expect(
            demo.contains("PlayerChromeLayout.coverRect("),
            "封面命中区没从 PlayerChromeLayout.coverRect 派生（画的和点的会脱节）"
        )
    }

    @Test("播放壳几何集中在一处（真机 pt 常量）")
    func chromeLayoutIsSingleSource() {
        guard let components = source("TingFi/Views/Player/PlayerContentComponents.swift") else {
            Issue.record("PlayerContentComponents.swift 读取失败（fail-closed）")
            return
        }
        #expect(components.contains("enum PlayerChromeLayout"), "PlayerChromeLayout 不见了（真机/演示几何会各写一套）")
        #expect(components.contains("static func coverRect("), "PlayerChromeLayout.coverRect 不见了")
        #expect(components.contains("static func artworkSide("), "PlayerChromeLayout.artworkSide 不见了")
    }
}
