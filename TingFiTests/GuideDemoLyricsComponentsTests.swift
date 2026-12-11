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

    // MARK: - 跟唱条提示浮层与命中（2026-12-11 真机反馈）

    @Test("跟唱条提示 / 反馈行是浮层，不参与控制条 VStack 排版")
    func karaokeHintsAreOverlay() {
        guard let bar = source("TingFi/Views/Player/KaraokeBarContent.swift") else {
            Issue.record("KaraokeBarContent.swift 读取失败（fail-closed）")
            return
        }
        guard let bodyStart = bar.range(of: "var body: some View {"),
              let overlayStart = bar.range(of: ".overlay(alignment: .top)", range: bodyStart.upperBound ..< bar.endIndex)
        else {
            Issue.record("KaraokeBarContent 没把提示行改成 .overlay(alignment: .top) 浮层（控制条会跳高）")
            return
        }
        // body 里 overlay 之前 = 参与排版的 VStack 段：提示 / 反馈行不得出现在这里
        let laidOut = bar[bodyStart.upperBound ..< overlayStart.lowerBound]
        #expect(
            !laidOut.contains("isWaitingABEnd"),
            "AB 等终点提示行又回到 VStack 排版序列（控制条跳高 → 演示命中整体偏低一行）"
        )
        #expect(
            !laidOut.contains("noticeRow"),
            "对齐入口反馈行又回到 VStack 排版序列（控制条跳高 → 命中错位）"
        )
        #expect(
            !laidOut.contains("noticeText"),
            "演示提示行又回到 VStack 排版序列（控制条跳高 → 命中错位）"
        )
        #expect(
            bar[overlayStart.upperBound...].contains("alignmentGuide(.top)"),
            "提示浮层没贴住控制条上沿（会压到胶囊行）"
        )
    }

    @Test("演示跟唱命中表由 KaraokeBarLayout.metrics 派生，胶囊补到 44pt")
    func karaokeHitTableDerivesFromLayout() {
        guard let demo = source("TingFi/Views/Utility/GuideDemoKaraoke.swift") else {
            Issue.record("GuideDemoKaraoke.swift 读取失败（fail-closed）")
            return
        }
        #expect(
            demo.contains("KaraokeBarLayout.metrics("),
            "演示命中表不再与真机 KaraokeBarLayout.metrics 同源（会再次漂移）"
        )
        #expect(demo.contains("hitMetrics("), "演示胶囊命中没走 44×44 下限扩展")
        #expect(
            demo.contains("minimumHitSide: CGFloat = 44"),
            "胶囊 44pt 最小可点面积被改小或删除"
        )
    }

    @Test("AB 等终点不改变控制条纵向几何（提示行是浮层）")
    @MainActor
    func abHintDoesNotShiftBarGeometry() {
        let idle = KaraokeBarLayout.metrics(
            containerWidth: 393,
            containerHeight: 852,
            bottomInset: 34,
            speed: 1.0,
            isWaitingABEnd: false
        )
        let waiting = KaraokeBarLayout.metrics(
            containerWidth: 393,
            containerHeight: 852,
            bottomInset: 34,
            speed: 1.0,
            isWaitingABEnd: true
        )
        #expect(waiting.bar == idle.bar, "等选终点提示改变了控制条高度")
        #expect(waiting.prev == idle.prev)
        #expect(waiting.play == idle.play)
        #expect(waiting.next == idle.next)
        let pairs = [(waiting.speed, idle.speed), (waiting.loop, idle.loop), (waiting.ab, idle.ab), (waiting.align, idle.align)]
        for (waitingPill, idlePill) in pairs {
            #expect(
                waitingPill.minY == idlePill.minY && waitingPill.height == idlePill.height,
                "胶囊行纵向位置 / 高度随提示行变化（宽度随 AB… 文案变化是预期的）"
            )
        }
    }

    @Test("演示胶囊命中扩到 44×44 且互不重叠")
    @MainActor
    func pillHitsExpandToMinimum() {
        let bar = DemoKaraokeChrome.barMetrics(speed: 1.0, abLoop: nil)
        let hits = DemoKaraokeChrome.hitMetrics(bar)
        let pills = [hits.speed, hits.loop, hits.ab, hits.align]
        for rect in pills {
            #expect(rect.width >= 44 - 0.001, "胶囊命中宽度不足 44pt")
            #expect(rect.height >= 44 - 0.001, "胶囊命中高度不足 44pt")
        }
        for index in 0 ..< (pills.count - 1) {
            #expect(
                pills[index].maxX <= pills[index + 1].minX + 0.001,
                "扩展后的相邻胶囊命中矩形重叠"
            )
        }
    }
}
