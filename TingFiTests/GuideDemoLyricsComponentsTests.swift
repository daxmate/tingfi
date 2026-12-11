//
//  GuideDemoLyricsComponentsTests.swift
//  TingFiTests
//
//  帮助页演示「歌词 / 歌词搜索 / 跟唱」复用真组件契约（批 A2，2026-12-11 立）。
//
//  背景：这三段演示原先手绘复刻（DemoPhoneLyrics / DemoPhoneSearch / DemoKaraokeLayer 各自
//  一套字号与配色），真机一改版式就会漂移。改为「真机 393×852 画布 + 真机组件的展示层」后，
//  真机与演示必须调用同一份组件；本文件把这条接线钉成可执行断言。
//
//  只断言「存在性与调用点」（纯读源码），不碰行为 —— 视觉仍由用户在真机验收。
//

import Foundation
import Testing

@testable import TingFi

struct GuideDemoLyricsComponentsTests {
    /// 仓库根：本文件位于 <repo>/TingFiTests/ 下 → 上两级
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) -> String? {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 歌词行

    @Test("真机歌词页与演示都用 LyricsLineRow / LyricsLinesDisplay（同一份行渲染）")
    func lyricsRowsSharedWithDemo() {
        guard let lyricsPage = source("TingFi/Views/Player/LyricsView+LyricsContent.swift") else {
            Issue.record("LyricsView+LyricsContent.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            lyricsPage.contains("LyricsLineRow("),
            "真机歌词页没调用 LyricsLineRow（行渲染又内联了，演示会与真机脱节）"
        )
        // 行样式表只能有一份：搬家前的阈值链不得回到真机壳里
        #expect(
            !lyricsPage.contains("func fontForLine("),
            "真机壳又出现 fontForLine（样式表应只在 LyricsLineRow.LyricsLineStyle）"
        )

        guard let demoLyrics = source("TingFi/Views/Utility/GuideDemoPlayer.swift") else {
            Issue.record("GuideDemoPlayer.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            demoLyrics.contains("LyricsLinesDisplay("),
            "演示全屏歌词没调用 LyricsLinesDisplay（改回手绘？）"
        )
        #expect(
            demoLyrics.contains("DemoPhoneCanvas {"),
            "演示歌词页没走 393×852 画布 DemoPhoneCanvas"
        )

        guard let demoKaraoke = source("TingFi/Views/Utility/GuideDemoKaraoke.swift") else {
            Issue.record("GuideDemoKaraoke.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            demoKaraoke.contains("LyricsLinesDisplay("),
            "跟唱演示没复用 LyricsLinesDisplay（逐字 / AB 端点会和真机两套实现）"
        )
        // 旧沙盒几何必须退役
        #expect(
            !demoKaraoke.contains("DemoKaraokeLayout"),
            "跟唱演示又出现旧沙盒几何 DemoKaraokeLayout（命中必须真机 pt）"
        )
    }

    // MARK: - 跟唱控制条

    @Test("真机跟唱条与演示都用 KaraokeBarContent")
    func karaokeBarSharedWithDemo() {
        guard let bar = source("TingFi/Views/Player/KaraokeControlBar.swift") else {
            Issue.record("KaraokeControlBar.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            bar.contains("KaraokeBarContent("),
            "真机跟唱条没调用 KaraokeBarContent（版式又内联了）"
        )

        guard let demoKaraoke = source("TingFi/Views/Utility/GuideDemoKaraoke.swift") else {
            Issue.record("GuideDemoKaraoke.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            demoKaraoke.contains("KaraokeBarContent("),
            "跟唱演示没调用真机控制条 KaraokeBarContent"
        )
        #expect(
            demoKaraoke.contains("DemoPhoneCanvas {"),
            "跟唱层没走 393×852 画布 DemoPhoneCanvas"
        )
    }

    // MARK: - 歌词搜索

    @Test("真机歌词搜索页与演示都用 LyricsSearchContent")
    func lyricsSearchSharedWithDemo() {
        guard let search = source("TingFi/Views/Player/LyricsSearchView.swift") else {
            Issue.record("LyricsSearchView.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            search.contains("LyricsSearchContent("),
            "真机歌词搜索页没调用 LyricsSearchContent（版式又内联了）"
        )
        #expect(
            search.contains("onApply:"),
            "真机搜索页没把候选应用动作交给内容层（apply 接线断了）"
        )

        guard let demoPlayer = source("TingFi/Views/Utility/GuideDemoPlayer.swift") else {
            Issue.record("GuideDemoPlayer.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            demoPlayer.contains("LyricsSearchContent("),
            "演示歌词搜索页没调用真机 LyricsSearchContent"
        )
    }

    // MARK: - 演示约束

    @Test("演示歌词/搜索/跟唱页不硬编码可见中文与旧几何")
    func demoPagesAvoidHardcodedCopy() {
        let paths = [
            "TingFi/Views/Utility/GuideDemoKaraoke.swift",
            "TingFi/Views/Utility/GuideDemoPlayer.swift",
        ]
        for path in paths {
            guard let text = source(path) else {
                Issue.record("\(path) 读取失败（fail-closed）")
                continue
            }
            #expect(
                !text.contains("正在播放"),
                "\(path) 又出现硬编码中文「正在播放」（可见文案必须走 Localized）"
            )
            #expect(
                !text.contains("DemoKaraokeMetrics.rects("),
                "\(path) 又用回沙盒坐标的 DemoKaraokeMetrics.rects（命中必须真机 pt）"
            )
        }
    }
}
