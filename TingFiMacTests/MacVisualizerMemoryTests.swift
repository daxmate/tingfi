//
//  MacVisualizerMemoryTests.swift
//  TingFiMacTests
//
//  频谱可见性门控 + 停止播放内存归还的纯逻辑测试。
//  随生产源码编入本 target：MacWindowVisibility.swift / MemoryReliefPolicy.swift
//  （本 target 不链接 App，习惯是直接编入被测源文件）。
//

import XCTest

final class MacVisualizerMemoryTests: XCTestCase {
    // MARK: - 窗口可见性（MacWindowVisibilityRule）

    func testNoWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: false,
                isVisible: true,
                isMiniaturized: false,
                occlusionVisible: true
            ),
            "没有窗口（还未挂到 window / 已脱离）必须判不可见"
        )
    }

    func testMiniaturizedWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: true,
                isMiniaturized: true,
                occlusionVisible: true
            ),
            "最小化的窗口 isVisible 仍为 true，必须由 isMiniaturized 拦下"
        )
    }

    func testOccludedWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: true,
                isMiniaturized: false,
                occlusionVisible: false
            ),
            "被不透明窗口完全遮挡（occlusion 不含 .visible）必须停画"
        )
    }

    func testOrderedOutWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: false,
                isMiniaturized: false,
                occlusionVisible: false
            ),
            "orderOut 后窗口不 visible，必须停画"
        )
    }

    func testVisibleUnoccludedWindowIsVisible() {
        XCTAssertTrue(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: true,
                isMiniaturized: false,
                occlusionVisible: true
            ),
            "正常可见（未最小化、遮挡状态含 .visible）必须继续绘制"
        )
    }

    // MARK: - 内存归还策略（MemoryReliefPolicy）

    func testPlaybackStoppingRelievesMemory() {
        XCTAssertTrue(
            MemoryReliefPolicy.shouldRelieve(previous: .playing, current: .stopped),
            "播放 → 停止 必须归还"
        )
    }

    func testPausingDoesNotRelieveMemory() {
        XCTAssertFalse(
            MemoryReliefPolicy.shouldRelieve(previous: .playing, current: .paused),
            "暂停不是停止：不许在暂停瞬间清封面缓存"
        )
    }

    func testPlayingNeverRelievesMemory() {
        XCTAssertFalse(MemoryReliefPolicy.shouldRelieve(previous: .playing, current: .playing))
        XCTAssertFalse(MemoryReliefPolicy.shouldRelieve(previous: .paused, current: .playing))
        XCTAssertFalse(MemoryReliefPolicy.shouldRelieve(previous: .stopped, current: .playing))
    }

    func testUnknownPreviousPhaseDoesNotRelieveMemory() {
        XCTAssertFalse(
            MemoryReliefPolicy.shouldRelieve(previous: nil, current: .stopped),
            "前一态未知（刚启动 / 视图刚重建）不归还，避免启动即清缓存"
        )
    }

    func testRepeatedStopDoesNotRelieveMemory() {
        XCTAssertFalse(
            MemoryReliefPolicy.shouldRelieve(previous: .stopped, current: .stopped),
            "重复 stopped 不重复触发（幂等）"
        )
    }

    func testPausedThenStoppedRelievesMemory() {
        XCTAssertTrue(
            MemoryReliefPolicy.shouldRelieve(previous: .paused, current: .stopped),
            "暂停后真正停止仍要归还"
        )
    }
}
