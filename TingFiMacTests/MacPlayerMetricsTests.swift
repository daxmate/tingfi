//
//  MacPlayerMetricsTests.swift
//  TingFiMacTests
//
//  播放页封面边长口径：比例缩放的三个档位（保底 / 区间 / 封顶）、8pt 量化、
//  单调性、异常输入兜底。生产实现：TingFi/Mac/MacPlayerMetrics.swift（不复制公式）。
//

import CoreGraphics
import XCTest

final class MacPlayerMetricsTests: XCTestCase {
    private func side(_ width: CGFloat, _ height: CGFloat) -> CGFloat {
        MacPlayerMetrics.artworkSide(containerWidth: width, containerHeight: height)
    }

    private func assertInBand(_ value: CGFloat, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(value, MacPlayerMetrics.artworkMinSide, message, file: file, line: line)
        XCTAssertLessThanOrEqual(value, MacPlayerMetrics.artworkMaxSide, message, file: file, line: line)
        XCTAssertEqual(
            value.truncatingRemainder(dividingBy: MacPlayerMetrics.artworkQuantize),
            0,
            "\(message)（必须是 8 的倍数，实际 \(value)）",
            file: file,
            line: line
        )
    }

    // MARK: - 三档实例

    func testMidSizeUsesWidthRatio() {
        // 800 × 0.36 = 288；288 < 700 × 0.50 = 350 → 取宽
        XCTAssertEqual(side(800, 700), 288, "中等尺寸按宽度比例取 288")
    }

    func testNarrowContainerFallsBackToMinimum() {
        // 600 × 0.36 = 216 → 抬到下限 240
        XCTAssertEqual(side(600, 650), 240, "窄容器保底 240")
    }

    func testLargeContainerClampsToMaximum() {
        // 1980 × 0.36 = 712.8；1300 × 0.50 = 650 → 封顶 360
        XCTAssertEqual(side(1980, 1300), 360, "大屏封顶 360")
    }

    func testHeightCanBeTheLimitingDimension() {
        // 1400 × 0.36 = 504；600 × 0.50 = 300 → 取高，再向下量化到 296
        XCTAssertEqual(side(1400, 600), 296, "矮而宽的详情区按高度比例取 296（300 量化到 8 的倍数）")
    }

    // MARK: - 边界

    func testExactMinimumBoundary() {
        XCTAssertEqual(side(667, 480), 240, "比例结果恰为 240 时不被量化压低")
    }

    func testExactMaximumBoundary() {
        XCTAssertEqual(side(1000, 720), 360, "比例结果恰为 360 时保持 360")
    }

    func testJustBelowMaximumQuantizesDown() {
        // 718 × 0.50 = 359 → 向下量化到 352
        XCTAssertEqual(side(1000, 718), 352, "略低于上限按 8 向下取整")
    }

    func testQuantizationFloorsNotRounds() {
        // 797 × 0.36 = 286.92：四舍五入会得 288，向下取整得 280 → 断言 280 证明是 floor
        XCTAssertEqual(side(797, 2000), 280, "量化一律向下（286.92 → 280）")
    }

    // MARK: - 不变量（抽样）

    func testAlwaysWithinBandAndQuantized() {
        let widths: [CGFloat] = [1, 100, 240, 333, 480, 555, 667, 800, 999, 1200, 1600, 2000, 3000]
        let heights: [CGFloat] = [1, 120, 300, 480, 600, 720, 900, 1200, 1600, 2600]
        for w in widths {
            for h in heights {
                assertInBand(side(w, h), "W=\(w) H=\(h)")
            }
        }
    }

    // MARK: - 单调性

    func testMonotonicNonDecreasingInWidth() {
        var previous = side(0, 900)
        for width in stride(from: CGFloat(1), through: 1600, by: 7) {
            let current = side(width, 900)
            XCTAssertGreaterThanOrEqual(current, previous, "宽度 \(width) 处结果不应变小")
            previous = current
        }
    }

    func testMonotonicNonDecreasingInHeight() {
        var previous = side(900, 0)
        for height in stride(from: CGFloat(1), through: 1600, by: 7) {
            let current = side(900, height)
            XCTAssertGreaterThanOrEqual(current, previous, "高度 \(height) 处结果不应变小")
            previous = current
        }
    }

    func testMonotonicAlongDiagonal() {
        var previous = side(0, 0)
        for step in stride(from: CGFloat(1), through: 1400, by: 11) {
            let current = side(step, step)
            XCTAssertGreaterThanOrEqual(current, previous, "对角尺寸 \(step) 处结果不应变小")
            previous = current
        }
    }

    // MARK: - 异常输入

    func testZeroAndNegativeInputsFallBackToMinimum() {
        XCTAssertEqual(side(0, 0), 240, "全零兜底 240")
        XCTAssertEqual(side(-100, 900), 240, "负宽兜底 240")
        XCTAssertEqual(side(900, -100), 240, "负高兜底 240")
        XCTAssertEqual(side(0, 1300), 240, "宽度为零兜底 240")
        XCTAssertEqual(side(1980, 0), 240, "高度为零兜底 240")
    }

    func testNonFiniteInputsFallBackToMinimum() {
        XCTAssertEqual(side(.nan, 900), 240, "NaN 宽兜底 240")
        XCTAssertEqual(side(900, .nan), 240, "NaN 高兜底 240")
        XCTAssertEqual(side(.infinity, 900), 240, "无穷宽兜底 240")
        XCTAssertEqual(side(900, -.infinity), 240, "负无穷高兜底 240")
        XCTAssertEqual(side(.infinity, .infinity), 240, "双无穷兜底 240")
    }

    func testHugeFiniteInputsClampToMaximum() {
        let huge = CGFloat.greatestFiniteMagnitude
        XCTAssertEqual(side(huge, huge), 360, "极大有限值封顶 360")
        assertInBand(side(huge, huge), "极大值")
    }
}
