//
//  MacPlayerContentWidthTests.swift
//  TingFiMacTests
//
//  播放页三排对齐的纯逻辑口径（2026-12-09）：
//    · 统一内容宽度 `MacPlayerMetrics.contentWidth(availableWidth:)` 的三档与异常输入
//    · 收起态固定项左右落位与内容宽度不够时的取舍（`MacToolbarCollapsedLayout.placement`）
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

    // MARK: - 收起态固定项左右落位（2026-12-09 音量移到最左）

    func testAllPinnedAt420PutsVolumeLeadingAndIconsTrailing() {
        // 关键回归：420 宽三项全 pin 时音量不再被宽度判定丢弃。
        // 左侧额度 (420-136)/2 = 142 ≥ 92（音量），右侧额度同样 142 ≥ 90（两图标 + chevron）。
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement(
                [.favorite, .queue, .volume],
                contentWidth: 420
            ),
            MacToolbarCollapsedPlacement(leading: [.volume], trailing: [.favorite, .queue])
        )
    }

    func testVolumeOnlyPinsLeadingOnly() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.volume], contentWidth: 420),
            MacToolbarCollapsedPlacement(leading: [.volume], trailing: [])
        )
    }

    func testIconOnlyPinsTrailingOnly() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.favorite, .queue], contentWidth: 420),
            MacToolbarCollapsedPlacement(leading: [], trailing: [.favorite, .queue])
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.favorite], contentWidth: 420),
            MacToolbarCollapsedPlacement(leading: [], trailing: [.favorite])
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.queue], contentWidth: 420),
            MacToolbarCollapsedPlacement(leading: [], trailing: [.queue])
        )
    }

    func testNarrowContentKeepsOnlyChevron() {
        // 240 宽：单侧额度 (240-136)/2 = 52，音量 92 与图标组 90 都放不下 → 两侧都空（只剩 chevron）
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement(
                [.favorite, .queue, .volume],
                contentWidth: 240
            ),
            .empty
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.volume], contentWidth: 240),
            .empty
        )
    }

    func testNothingPinnedStaysEmpty() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([], contentWidth: 420),
            .empty
        )
    }

    func testWideContentKeepsBothSides() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement(
                [.favorite, .queue, .volume],
                contentWidth: 600
            ),
            MacToolbarCollapsedPlacement(leading: [.volume], trailing: [.favorite, .queue])
        )
    }

    func testPlacementPreservesTrailingInputOrder() {
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.queue, .favorite], contentWidth: 420),
            MacToolbarCollapsedPlacement(leading: [], trailing: [.queue, .favorite])
        )
    }

    func testInvalidContentWidthDropsVolumeOnly() {
        // 未测量 / 非法宽度：保守保留右侧图标、左侧音量不显示（沿用旧语义）
        let expected = MacToolbarCollapsedPlacement(leading: [], trailing: [.favorite])
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.favorite, .volume], contentWidth: .nan),
            expected
        )
        XCTAssertEqual(
            MacToolbarCollapsedLayout.placement([.favorite, .volume], contentWidth: 0),
            expected
        )
    }
}
