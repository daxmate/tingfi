//
//  MacPlayerContentWidthTests.swift
//  TingFiMacTests
//
//  播放页三排对齐的纯逻辑口径（2026-12-09）：
//    · 统一内容宽度 `MacPlayerMetrics.contentWidth(availableWidth:)` 的三档与异常输入
//    · 收起态固定项在内容宽度不够时的取舍（`MacToolbarCollapsedLayout.fittedControls`）
//
//  生产实现：TingFi/Mac/MacPlayerMetrics.swift、TingFi/Mac/MacPlayerToolbarDrawerModel.swift
//  （不复制公式；本文件不依赖截图 / 模拟器）。
//

import CoreGraphics
import XCTest

final class MacPlayerContentWidthTests: XCTestCase {
    // MARK: - 统一内容宽度

    func testWideSectionCapsAt420() {
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: 900), 420)
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: 484), 420)
    }

    func testNarrowSectionFollowsAvailableWidth() {
        // 400 - 64 = 336：介于下限与上限之间，按可用宽度线性收缩
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: 400), 336)
    }

    func testVeryNarrowSectionStopsAtMinimum() {
        // 300 - 64 = 236 → 抬到下限 240；比实际内宽略大由 frame(maxWidth:) 自然压缩
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: 300), 240)
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: 120), 240)
    }

    func testInvalidWidthFallsBackToCap() {
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: 0), 420)
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: -10), 420)
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: .nan), 420)
        XCTAssertEqual(MacPlayerMetrics.contentWidth(availableWidth: .infinity), 420)
    }

    func testNeverWiderThanCapAndMonotonic() {
        // 从 1 开始：0 是「未测量」哨兵值，按设计回落到上限 420（见上一个用例）
        var previous: CGFloat = 0
        for width in stride(from: CGFloat(1), through: 1200, by: 17) {
            let value = MacPlayerMetrics.contentWidth(availableWidth: width)
            XCTAssertLessThanOrEqual(value, MacPlayerMetrics.contentWidth, "W=\(width) 不得超过上限")
            XCTAssertGreaterThanOrEqual(value, previous, "W=\(width) 必须非递减")
            previous = value
        }
    }

    func testArtworkAndContentWidthShareTheSameSource() {
        // 视图层两条 maxWidth 都读同一个事实源，这里锁定上限值本身
        XCTAssertEqual(MacPlayerMetrics.contentWidth, 420)
    }

    // MARK: - 收起态固定项取舍

    func testAllPinnedAt420DropsVolume() {
        // 居中 transport 右缘到内容右缘仅 (420-136)/2 = 142；带音量项需 170 → 隐藏音量
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls(
                [.favorite, .queue, .volume],
                contentWidth: 420
            ),
            [.favorite, .queue]
        )
    }

    func testWideContentKeepsVolume() {
        // (600-136)/2 = 232 ≥ 170：音量项可以完整放下
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls(
                [.favorite, .queue, .volume],
                contentWidth: 600
            ),
            [.favorite, .queue, .volume]
        )
    }

    func testVolumeOnlyFitsAtCap() {
        // 只有音量项时 22(chevron) + 68 + 12 = 102 ≤ 142，可显示
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.volume], contentWidth: 420),
            [.volume]
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.volume], contentWidth: 240),
            []
        )
    }

    func testIconControlsAlwaysKeptEvenWhenTight() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.favorite, .queue], contentWidth: 240),
            [.favorite, .queue]
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.favorite], contentWidth: 240),
            [.favorite]
        )
    }

    func testFittedControlsPreserveInputOrder() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.queue, .favorite], contentWidth: 420),
            [.queue, .favorite]
        )
    }

    func testInvalidContentWidthDropsVolumeOnly() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.favorite, .volume], contentWidth: .nan),
            [.favorite]
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.fittedControls([.favorite, .volume], contentWidth: 0),
            [.favorite]
        )
    }

    func testEmptyInputStaysEmpty() {
        XCTAssertTrue(MacToolbarCollapsedLayout.fittedControls([], contentWidth: 420).isEmpty)
    }
}
