//
//  MacPlayerToolbarDrawerTests.swift
//  TingFiMacTests
//
//  播放工具栏折叠容器的纯逻辑口径（2026-12-09）：
//    · 收起态 transport 行右侧固定项判定（各 pin 组合 + 顺序）
//    · 收起态 A-B 徽标显示条件
//    · A-B 打点校验（B <= A 拒绝、清除后无区间、A 越过旧 B 时旧 B 作废）
//    · 展开 / 收起状态的 UserDefaults 读写
//
//  生产实现：TingFi/Mac/MacPlayerToolbarDrawerModel.swift（不复制判定逻辑）。
//

import Foundation
import XCTest

final class MacPlayerToolbarDrawerTests: XCTestCase {
    // MARK: - 收起态固定项

    func testCollapsedPinnedControlsNoneByDefault() {
        let settings = MacPlayerToolbarSettings()
        XCTAssertTrue(settings.collapsedPinnedControls.isEmpty)
    }

    func testCollapsedPinnedControlsOrderIsFavoriteQueueVolume() {
        let settings = MacPlayerToolbarSettings(
            pinFavoriteWhenCollapsed: true,
            pinQueueWhenCollapsed: true,
            pinVolumeWhenCollapsed: true
        )
        XCTAssertEqual(settings.collapsedPinnedControls, [.favorite, .queue, .volume])
    }

    func testCollapsedPinnedControlsSubsets() {
        // 单项：只开哪个就只出哪个
        XCTAssertEqual(
            MacPlayerToolbarSettings(pinFavoriteWhenCollapsed: true).collapsedPinnedControls,
            [.favorite]
        )
        XCTAssertEqual(
            MacPlayerToolbarSettings(pinQueueWhenCollapsed: true).collapsedPinnedControls,
            [.queue]
        )
        XCTAssertEqual(
            MacPlayerToolbarSettings(pinVolumeWhenCollapsed: true).collapsedPinnedControls,
            [.volume]
        )
        // 组合：顺序固定（与开关书写顺序无关）
        XCTAssertEqual(
            MacPlayerToolbarSettings(
                pinFavoriteWhenCollapsed: false,
                pinQueueWhenCollapsed: true,
                pinVolumeWhenCollapsed: true
            ).collapsedPinnedControls,
            [.queue, .volume]
        )
        XCTAssertEqual(
            MacPlayerToolbarSettings(
                pinFavoriteWhenCollapsed: true,
                pinQueueWhenCollapsed: false,
                pinVolumeWhenCollapsed: true
            ).collapsedPinnedControls,
            [.favorite, .volume]
        )
    }

    func testCollapsedPinnedControlsViaVisibilitySeam() {
        XCTAssertEqual(
            MacToolbarDrawerVisibility.collapsedPinnedControls(
                pinFavorite: true, pinQueue: false, pinVolume: true
            ),
            [.favorite, .volume]
        )
        XCTAssertTrue(
            MacToolbarDrawerVisibility.collapsedPinnedControls(
                pinFavorite: false, pinQueue: false, pinVolume: false
            ).isEmpty
        )
    }

    // MARK: - 收起态 A-B 徽标

    func testABBadgeOnlyWhenCollapsedAndRunning() {
        // 收起 + 有区间 + 开关开 = 显示
        XCTAssertTrue(MacToolbarDrawerVisibility.showsABBadge(isExpanded: false, hasInterval: true, isEnabled: true))
        // 展开态不挂徽标（容器内按钮自身表达）
        XCTAssertFalse(MacToolbarDrawerVisibility.showsABBadge(isExpanded: true, hasInterval: true, isEnabled: true))
        // 无区间 / 开关关 = 不显示
        XCTAssertFalse(MacToolbarDrawerVisibility.showsABBadge(isExpanded: false, hasInterval: false, isEnabled: true))
        XCTAssertFalse(MacToolbarDrawerVisibility.showsABBadge(isExpanded: false, hasInterval: true, isEnabled: false))
    }

    // MARK: - A-B 打点

    func testMarkBWithoutAFails() {
        var draft = MacABLoopDraft()
        XCTAssertFalse(draft.markB(12))
        XCTAssertNil(draft.aPoint)
        XCTAssertNil(draft.bPoint)
        XCTAssertNil(draft.interval)
    }

    func testMarkBAtOrBeforeAFails() {
        var draft = MacABLoopDraft()
        draft.markA(10)
        XCTAssertFalse(draft.markB(10))
        XCTAssertFalse(draft.markB(9.5))
        XCTAssertNil(draft.interval)
        // 非法 B 不改动现状（A 仍在，B 仍为 nil）
        XCTAssertEqual(draft.aPoint, 10)
        XCTAssertNil(draft.bPoint)
    }

    func testMarkBAfterABuildsInterval() {
        var draft = MacABLoopDraft()
        draft.markA(12)
        XCTAssertTrue(draft.markB(38))
        XCTAssertEqual(draft.interval, MacABInterval(start: 12, end: 38))
        XCTAssertEqual(draft.interval?.duration, 26)
    }

    func testClearRemovesInterval() {
        var draft = MacABLoopDraft()
        draft.markA(12)
        XCTAssertTrue(draft.markB(38))
        draft.clear()
        XCTAssertNil(draft.aPoint)
        XCTAssertNil(draft.bPoint)
        XCTAssertNil(draft.interval)
    }

    func testMarkAAfterOldBInvalidatesB() {
        var draft = MacABLoopDraft()
        draft.markA(12)
        XCTAssertTrue(draft.markB(38))
        // A 移到 40（越过旧 B）→ 旧 B 作废，不会留下 start > end 的区间
        draft.markA(40)
        XCTAssertNil(draft.bPoint)
        XCTAssertNil(draft.interval)
    }

    func testMarkAIgnoringNonFiniteOrNegative() {
        var draft = MacABLoopDraft()
        draft.markA(.infinity)
        draft.markA(-3)
        XCTAssertNil(draft.aPoint)
        draft.markA(5)
        XCTAssertEqual(draft.aPoint, 5)
    }

    func testCanMarkB() {
        var draft = MacABLoopDraft()
        XCTAssertFalse(draft.canMarkB(at: 30)) // 没有 A 点
        draft.markA(10)
        XCTAssertFalse(draft.canMarkB(at: 10))
        XCTAssertFalse(draft.canMarkB(at: 9))
        XCTAssertTrue(draft.canMarkB(at: 10.01))
    }

    func testInitSeedsValidIntervalOnly() {
        XCTAssertNil(MacABLoopDraft(aPoint: 5, bPoint: 5).interval)
        XCTAssertNil(MacABLoopDraft(aPoint: 9, bPoint: 3).interval)
        XCTAssertEqual(
            MacABLoopDraft(aPoint: 5, bPoint: 8).interval,
            MacABInterval(start: 5, end: 8)
        )
    }

    // MARK: - A-B 单按钮三态（2026-12-09 用户拍板）

    func testStageResolution() {
        XCTAssertEqual(MacABLoopStage.resolve(MacABLoopDraft()), .idle)
        XCTAssertEqual(MacABLoopStage.resolve(MacABLoopDraft(aPoint: 12)), .awaitingB)
        XCTAssertEqual(MacABLoopStage.resolve(MacABLoopDraft(aPoint: 12, bPoint: 38)), .looping)
        // 非法 B 不会构成区间 → 仍是「等 B」
        XCTAssertEqual(MacABLoopStage.resolve(MacABLoopDraft(aPoint: 12, bPoint: 12)), .awaitingB)
    }

    func testStageButtonTextAndAccent() {
        // 图标是文字：空闲 / 循环中都是 AB，「等 B」是 B（SF Symbols 没有 AB 字形）
        XCTAssertEqual(MacABLoopStage.idle.buttonText, "AB")
        XCTAssertEqual(MacABLoopStage.awaitingB.buttonText, "B")
        XCTAssertEqual(MacABLoopStage.looping.buttonText, "AB")
        // 只有循环中走强调色
        XCTAssertFalse(MacABLoopStage.idle.isAccent)
        XCTAssertFalse(MacABLoopStage.awaitingB.isAccent)
        XCTAssertTrue(MacABLoopStage.looping.isAccent)
        // 三态各有独立帮助文案 key（8 套 lproj 同步）
        XCTAssertEqual(MacABLoopStage.idle.helpKey, "ab_loop_button_set_a_help")
        XCTAssertEqual(MacABLoopStage.awaitingB.helpKey, "ab_loop_button_set_b_help")
        XCTAssertEqual(MacABLoopStage.looping.helpKey, "ab_loop_button_clear_help")
    }

    func testAdvanceCycleIdleToAwaitingBLoopingCleared() {
        var draft = MacABLoopDraft()

        XCTAssertEqual(draft.advance(at: 12), .awaitingB(12))
        XCTAssertEqual(draft.aPoint, 12)
        XCTAssertNil(draft.bPoint)

        XCTAssertEqual(draft.advance(at: 38), .looping(MacABInterval(start: 12, end: 38)))
        XCTAssertEqual(draft.interval, MacABInterval(start: 12, end: 38))

        XCTAssertEqual(draft.advance(at: 20), .cleared)
        XCTAssertNil(draft.aPoint)
        XCTAssertNil(draft.bPoint)
        XCTAssertEqual(MacABLoopStage.resolve(draft), .idle)
    }

    func testAdvanceInvalidBKeepsAwaitingB() {
        var draft = MacABLoopDraft()
        draft.markA(12)
        // B <= A：不设 B、保持本态
        XCTAssertEqual(draft.advance(at: 12), .invalidB)
        XCTAssertEqual(draft.advance(at: 9), .invalidB)
        XCTAssertEqual(MacABLoopStage.resolve(draft), .awaitingB)
        XCTAssertNil(draft.bPoint)
        // 之后合法的 B 仍能成区间
        XCTAssertEqual(draft.advance(at: 12.5), .looping(MacABInterval(start: 12, end: 12.5)))
    }

    func testAdvanceIgnoresInvalidTime() {
        var draft = MacABLoopDraft()
        XCTAssertEqual(draft.advance(at: .nan), .ignored)
        XCTAssertEqual(draft.advance(at: -1), .ignored)
        XCTAssertEqual(MacABLoopStage.resolve(draft), .idle)
    }

    // MARK: - 刻度拖动约束

    func testDragACannotCrossB() {
        var draft = MacABLoopDraft(aPoint: 10, bPoint: 20)
        draft.dragA(to: 25)
        XCTAssertEqual(draft.aPoint ?? -1, 20 - MacABLoopDraft.minTickGap, accuracy: 0.000_001)
        XCTAssertEqual(draft.bPoint, 20)
        // 正常区间内移动不受影响
        draft.dragA(to: 5)
        XCTAssertEqual(draft.aPoint, 5)
    }

    func testDragAClampedToZeroWhenBIsNearZero() {
        var draft = MacABLoopDraft()
        draft.markA(0.05)
        draft.dragB(to: 0.15)
        // B = 0.15 → A 最多到 0.05；再往左拖是 0，不会出现负数
        draft.dragA(to: -5)
        XCTAssertEqual(draft.aPoint, 0)
        XCTAssertEqual(draft.bPoint ?? -1, 0.15, accuracy: 0.000_001)
    }

    func testDragBStaysAfterA() {
        var draft = MacABLoopDraft(aPoint: 10)
        draft.dragB(to: 3)
        XCTAssertEqual(draft.bPoint ?? -1, 10 + MacABLoopDraft.minTickGap, accuracy: 0.000_001)
        XCTAssertEqual(draft.interval, MacABInterval(start: 10, end: 10.1))
        draft.dragB(to: 40)
        XCTAssertEqual(draft.bPoint, 40)
    }

    func testDragBIgnoredWithoutA() {
        var draft = MacABLoopDraft()
        draft.dragB(to: 30)
        XCTAssertNil(draft.bPoint)
    }

    // MARK: - 刻度几何（纯函数）

    func testTickXEndpointsAndInsetZero() {
        // inset = 0：x 就是 fraction * 宽度
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0, trackWidth: 400, inset: 0), 0)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0.5, trackWidth: 400, inset: 0), 200)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 1, trackWidth: 400, inset: 0), 400)
    }

    func testTickXInsetShrinksUsableTrack() {
        // 内缩 10：0 点落在 10，1 点落在 390，中点仍是 200
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0, trackWidth: 400, inset: 10), 10)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 1, trackWidth: 400, inset: 10), 390)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0.5, trackWidth: 400, inset: 10), 200)
    }

    func testTickXClampsAndRejectsBadInput() {
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: -1, trackWidth: 400, inset: 10), 10)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 2, trackWidth: 400, inset: 10), 390)
        // 宽度非法 / 内缩非法 / 内缩吃掉全部宽度：回 0，不产生 NaN
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0.5, trackWidth: 0, inset: 10), 0)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0.5, trackWidth: .infinity, inset: 10), 0)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0.5, trackWidth: 400, inset: -4), 0)
        XCTAssertEqual(MacABTickGeometry.tickX(fraction: 0.5, trackWidth: 20, inset: 10), 10)
    }

    func testFractionAtXIsInverseOfTickX() {
        let width: CGFloat = 320
        for fraction in [0.0, 0.1, 0.5, 0.9, 1.0] {
            let x = MacABTickGeometry.tickX(fraction: fraction, trackWidth: width, inset: 10)
            let round = MacABTickGeometry.fraction(atX: x, trackWidth: width, inset: 10)
            XCTAssertEqual(round, fraction, accuracy: 0.000_001)
        }
        // 越界落点夹在 [0, 1]
        XCTAssertEqual(MacABTickGeometry.fraction(atX: -50, trackWidth: width, inset: 10), 0)
        XCTAssertEqual(MacABTickGeometry.fraction(atX: 900, trackWidth: width, inset: 10), 1)
        // 非法宽度不产生 NaN
        XCTAssertEqual(MacABTickGeometry.fraction(atX: 40, trackWidth: 20, inset: 10), 0)
    }

    func testTimeFractionRoundTrip() {
        let duration: TimeInterval = 200
        XCTAssertEqual(MacABTickGeometry.fraction(forTime: 0, duration: duration), 0)
        XCTAssertEqual(MacABTickGeometry.fraction(forTime: 50, duration: duration), 0.25)
        XCTAssertEqual(MacABTickGeometry.fraction(forTime: 200, duration: duration), 1)
        XCTAssertEqual(MacABTickGeometry.fraction(forTime: 500, duration: duration), 1)
        XCTAssertEqual(MacABTickGeometry.time(forFraction: 0.25, duration: duration), 50)
        // 时长非法：回 0，不产生 NaN
        XCTAssertEqual(MacABTickGeometry.fraction(forTime: 50, duration: 0), 0)
        XCTAssertEqual(MacABTickGeometry.time(forFraction: 0.25, duration: 0), 0)
        XCTAssertEqual(MacABTickGeometry.time(forFraction: .nan, duration: duration), 0)
    }

    // MARK: - 展开状态持久化

    func testDrawerExpandedDefaultsToCollapsed() {
        let defaults = MacTestSupport.freshDefaults("player-toolbar-drawer-default")
        XCTAssertFalse(MacPlayerToolbarDrawerState.loadExpanded(from: defaults))
    }

    func testDrawerExpandedRoundTrip() {
        let defaults = MacTestSupport.freshDefaults("player-toolbar-drawer-roundtrip")
        MacPlayerToolbarDrawerState.saveExpanded(true, to: defaults)
        XCTAssertTrue(MacPlayerToolbarDrawerState.loadExpanded(from: defaults))
        MacPlayerToolbarDrawerState.saveExpanded(false, to: defaults)
        XCTAssertFalse(MacPlayerToolbarDrawerState.loadExpanded(from: defaults))
    }

    func testDrawerExpandedUsesGlobalKey() {
        // 全局记忆（不跟窗口）：key 固定，换 defaults 实例读的是同一个 key
        let defaults = MacTestSupport.freshDefaults("player-toolbar-drawer-key")
        MacPlayerToolbarDrawerState.saveExpanded(true, to: defaults)
        XCTAssertEqual(defaults.object(forKey: MacPlayerToolbarDrawerState.expandedStorageKey) as? Bool, true)
    }
}
