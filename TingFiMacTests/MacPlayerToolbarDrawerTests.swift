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
