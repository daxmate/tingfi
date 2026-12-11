//
//  GuideDemoKaraokeGeometryTests.swift
//  TingFiTests
//
//  帮助页跟唱「实测几何」契约（2026-12-11，批 G）：
//  1. KaraokeBarContent 把七个可点元素的真实 frame 报到控制条坐标空间；
//  2. tapKaraoke 双击判定先于任何 contains 命中；实测命中先于布局估算回退；
//  3. 实测命中补到 44×44，相邻元素按实测缝隙中线切开。
//
//  纯源码 / 纯计算断言，不碰视觉；真机效果仍由用户验收。
//

import CoreGraphics
import Foundation
import Testing

@testable import TingFi

struct GuideDemoKaraokeGeometryTests {
    /// 仓库根：本文件位于 <repo>/TingFiTests/ 下 → 上两级
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) -> String? {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 组件侧：几何上报接线

    @Test("KaraokeBarContent 上报七个槽位的实测 frame（坐标空间 + 回调）")
    func barReportsMeasuredFrames() {
        guard let bar = source("TingFi/Views/Player/KaraokeBarContent.swift") else {
            Issue.record("KaraokeBarContent.swift 读取失败（fail-closed）")
            return
        }
        #expect(bar.contains("enum KaraokeBarSlot"), "缺少槽位枚举（七动作无法分槽上报）")
        #expect(bar.contains("struct KaraokeBarFrameReport"), "缺少实测几何报告类型")
        #expect(bar.contains("onFramesChange"), "组件没有暴露 onFramesChange 回调")
        #expect(
            bar.contains("coordinateSpace(name: KaraokeBarFrameReport.spaceName)"),
            "控制条根视图没有声明实测坐标空间"
        )
        let slots = [".prev", ".play", ".next", ".speed", ".loop", ".ab", ".align"]
        for slot in slots {
            #expect(
                bar.contains(".reportingKaraokeFrame(\(slot))"),
                "槽位 \(slot) 没有挂实测 frame 上报"
            )
        }
    }

    @Test("DemoKaraokeLayer 把实测 frame 换算到画布坐标后回调")
    func demoLayerTranslatesFramesToCanvas() {
        guard let layer = source("TingFi/Views/Utility/GuideDemoKaraoke.swift") else {
            Issue.record("GuideDemoKaraoke.swift 读取失败（fail-closed）")
            return
        }
        #expect(layer.contains("canvasSpaceName"), "演示层没有声明画布坐标空间")
        #expect(layer.contains("onFramesChange"), "演示层没有接入 onFramesChange")
        #expect(
            layer.contains("offsetBy(dx: origin.x, dy: origin.y)"),
            "控制条本地 frame 没有叠加实测原点换算到画布坐标"
        )
    }

    // MARK: - 状态机侧：双击顺序 + 实测优先

    @Test("tapKaraoke：双击判定先于任何按钮 / 歌词 contains")
    func doubleTapComesBeforeAnyHitTest() {
        guard let state = source("TingFi/Views/Utility/GuideDemoState.swift"),
              let body = functionBody(named: "tapKaraoke", in: state)
        else {
            Issue.record("GuideDemoState.tapKaraoke 读取失败（fail-closed）")
            return
        }
        guard let doubleTap = body.range(of: "isDoubleTap()") else {
            Issue.record("tapKaraoke 里没有双击判定（双击退出跟唱会失效）")
            return
        }
        guard let firstHit = body.range(of: "contains(") else {
            Issue.record("tapKaraoke 里没有命中判定")
            return
        }
        #expect(
            doubleTap.lowerBound < firstHit.lowerBound,
            "双击判定必须放在 tapKaraoke 最前（歌词行命中会吃掉第二次点按）"
        )
        #expect(
            body[doubleTap.upperBound...].contains("exitKaraoke()"),
            "双击分支没有退出跟唱"
        )
    }

    @Test("tapKaraoke：先读实测 karaokeFrames，再回退布局估算")
    func measuredFramesPreferredOverFallback() {
        guard let state = source("TingFi/Views/Utility/GuideDemoState.swift"),
              let body = functionBody(named: "tapKaraoke", in: state)
        else {
            Issue.record("GuideDemoState.tapKaraoke 读取失败（fail-closed）")
            return
        }
        guard let measured = body.range(of: "karaokeFrames") else {
            Issue.record("tapKaraoke 没读实测 karaokeFrames")
            return
        }
        guard let fallback = body.range(of: "DemoKaraokeChrome.hitMetrics(") else {
            Issue.record("tapKaraoke 缺少布局估算回退分支")
            return
        }
        #expect(
            measured.lowerBound < fallback.lowerBound,
            "实测 frame 必须先于布局估算读取（否则仍会点不中）"
        )
        #expect(body.contains("?? fallback"), "实测缺失时没有回退到布局估算")
    }

    // MARK: - 纯计算：实测命中扩展

    @Test("实测命中：无重叠时宽高补到 44×44")
    @MainActor
    func measuredHitsExpandToMinimum() {
        let report = KaraokeBarFrameReport(
            frames: [
                .prev: CGRect(x: 90, y: 500, width: 42, height: 42),
                .play: CGRect(x: 150, y: 494, width: 54, height: 54),
                .next: CGRect(x: 212, y: 500, width: 42, height: 42),
                .speed: CGRect(x: 10, y: 450, width: 40, height: 32),
                .loop: CGRect(x: 100, y: 450, width: 40, height: 32),
                .ab: CGRect(x: 190, y: 450, width: 40, height: 32),
                .align: CGRect(x: 280, y: 450, width: 40, height: 32),
            ],
            bar: CGRect(x: 0, y: 440, width: 393, height: 100)
        )
        guard let hits = DemoKaraokeChrome.hitMetrics(from: report) else {
            Issue.record("完整七槽位报告应能算出命中表")
            return
        }
        let rects = [hits.prev, hits.play, hits.next, hits.speed, hits.loop, hits.ab, hits.align]
        for rect in rects {
            #expect(rect.width >= 44 - 0.001, "实测命中宽度不足 44pt：\(rect)")
            #expect(rect.height >= 44 - 0.001, "实测命中高度不足 44pt：\(rect)")
        }
    }

    @Test("实测命中：相邻重叠时按实测缝隙中线切开")
    @MainActor
    func measuredHitsSplitAtMeasuredGap() {
        // 四个胶囊各 40pt 宽、间隔 2pt：扩展到 44 后必然互相重叠
        let report = KaraokeBarFrameReport(
            frames: [
                .prev: CGRect(x: 0, y: 500, width: 42, height: 42),
                .play: CGRect(x: 60, y: 494, width: 54, height: 54),
                .next: CGRect(x: 122, y: 500, width: 42, height: 42),
                .speed: CGRect(x: 40, y: 450, width: 40, height: 32),
                .loop: CGRect(x: 82, y: 450, width: 40, height: 32),
                .ab: CGRect(x: 124, y: 450, width: 40, height: 32),
                .align: CGRect(x: 166, y: 450, width: 40, height: 32),
            ],
            bar: CGRect(x: 0, y: 440, width: 393, height: 100)
        )
        guard let hits = DemoKaraokeChrome.hitMetrics(from: report) else {
            Issue.record("完整七槽位报告应能算出命中表")
            return
        }
        let pills = [hits.speed, hits.loop, hits.ab, hits.align]
        // 缝隙中线依次为 81 / 123 / 165
        let gaps: [(CGFloat, CGFloat)] = [(40, 82), (82, 124), (124, 166)]
        for index in 0 ..< (pills.count - 1) {
            let expectedCut = (gaps[index].0 + 40 + gaps[index].1) / 2
            #expect(
                abs(pills[index].maxX - expectedCut) < 0.001,
                "第 \(index) 个胶囊没有切在实测缝隙中线（\(pills[index].maxX) vs \(expectedCut)）"
            )
            #expect(
                pills[index].maxX <= pills[index + 1].minX + 0.001,
                "切开后相邻胶囊仍重叠"
            )
        }
        #expect(hits.speed.minX >= 0)
    }

    @Test("实测命中：槽位缺失返回 nil（让调用方回退，不崩）")
    @MainActor
    func measuredHitsMissingSlotReturnsNil() {
        let report = KaraokeBarFrameReport(
            frames: [.play: CGRect(x: 0, y: 0, width: 54, height: 54)],
            bar: CGRect(x: 0, y: 0, width: 393, height: 100)
        )
        #expect(DemoKaraokeChrome.hitMetrics(from: report) == nil, "缺槽位时应回退而不是给出错误命中")
    }

    // MARK: - 工具

    /// 取某个 private func 的函数体（到下一个同级 func 之前）；找不到返回 nil（fail-closed）
    private func functionBody(named name: String, in source: String) -> String? {
        guard let start = source.range(of: "func \(name)(") else { return nil }
        let rest = source[start.upperBound...]
        if let next = rest.range(of: "\n    private func ") {
            return String(rest[..<next.lowerBound])
        }
        return String(rest)
    }
}
