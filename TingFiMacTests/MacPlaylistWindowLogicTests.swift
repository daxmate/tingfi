//
//  MacPlaylistWindowLogicTests.swift
//  TingFiMacTests
//
//  T9 歌单独立窗口的纯逻辑覆盖（与 MacPlaylistWindowRules 同源直编，不依赖 App target）：
//    A. 刷新决策：.playlistsChanged 载荷 → 本窗口是否重读；
//    B. 排序写回：一次拖拽 → 单步 reorder 序列 → 按数据库语义回放后顺序正确；
//    C. 批量移动：源 / 目标歌单最终成员；
//    D. 只读兜底：歌单被删 / slug 找不到。
//

import Foundation
import XCTest

final class MacPlaylistWindowLogicTests: XCTestCase {
    // MARK: - A. 刷新决策

    func testMissingPayloadReloadsEverything() {
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: nil),
            "当前唯一 post 点发 nil：载荷未知必须保守全量刷新"
        )
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: nil, notificationObject: nil)
        )
    }

    func testNumberPayloadOnlyReloadsMatchingWindow() {
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: NSNumber(value: 7))
        )
        XCTAssertFalse(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: NSNumber(value: 8))
        )
    }

    func testArrayPayloadOnlyReloadsMatchingWindow() {
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: [Int64(3), 7])
        )
        XCTAssertFalse(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: [Int64(3), 9])
        )
    }

    func testUnknownOrEmptyPayloadFallsBackToReload() {
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: "unexpected"),
            "未知载荷按全量刷新处理"
        )
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: 7, notificationObject: Set<Int64>()),
            "空集合视为未知"
        )
        XCTAssertTrue(
            MacPlaylistWindowRules.shouldReload(windowPlaylistId: nil, notificationObject: [Int64(3)]),
            "窗口尚未绑定歌单 id 时不得漏刷"
        )
    }

    // MARK: - B. 排序

    func testSingleMoveMatchesSwiftUIListSemantics() {
        XCTAssertEqual(
            MacPlaylistWindowRules.movedOrder(count: 4, fromOffsets: [0], toOffset: 2),
            [1, 0, 2, 3]
        )
        XCTAssertEqual(
            MacPlaylistWindowRules.movedOrder(count: 3, fromOffsets: [2], toOffset: 0),
            [2, 0, 1]
        )
    }

    func testMultiSelectionMoveMatchesSwiftUIListSemantics() {
        XCTAssertEqual(
            MacPlaylistWindowRules.movedOrder(count: 5, fromOffsets: [0, 1], toOffset: 4),
            [2, 3, 0, 1, 4]
        )
        XCTAssertEqual(
            MacPlaylistWindowRules.movedOrder(count: 5, fromOffsets: [1, 2], toOffset: 0),
            [1, 2, 0, 3, 4]
        )
    }

    func testNoOpMoveProducesNoWrites() {
        XCTAssertTrue(MacPlaylistWindowRules.moves(count: 4, fromOffsets: [], toOffset: 2).isEmpty)
        XCTAssertEqual(MacPlaylistWindowRules.movedOrder(count: 0, fromOffsets: [0], toOffset: 1), [])
    }

    /// 按 DatabaseManager.reorderPlaylistItems 的语义（先 remove 再 insert）回放单步序列，
    /// 结果必须等于拖拽后的目标顺序 —— 这是「排序写回后顺序正确」的模型级证明。
    func testWriteBackMovesReproduceTargetOrder() {
        let cases: [(count: Int, from: IndexSet, to: Int, expected: [String])] = [
            (4, [2], 0, ["c", "a", "b", "d"]),
            (5, [0, 1], 4, ["c", "d", "a", "b", "e"]),
            (6, [4], 1, ["a", "e", "b", "c", "d", "f"]),
            (3, [0, 2], 1, ["a", "c", "b"]),
        ]
        let original = ["a", "b", "c", "d", "e", "f"]

        for item in cases {
            let source = Array(original.prefix(item.count))
            let plan = MacPlaylistWindowRules.moves(
                count: item.count,
                fromOffsets: item.from,
                toOffset: item.to
            )
            var replayed = source
            for move in plan {
                XCTAssertGreaterThanOrEqual(move.from, 0)
                XCTAssertLessThan(move.from, item.count)
                XCTAssertGreaterThanOrEqual(move.to, 0)
                XCTAssertLessThan(move.to, item.count)
                XCTAssertGreaterThan(move.from, move.to, "计划应只做「向右元素拖到左侧空位」")
                let moved = replayed.remove(at: move.from)
                replayed.insert(moved, at: move.to)
            }
            XCTAssertEqual(
                replayed,
                MacPlaylistWindowRules.movedOrder(
                    count: item.count,
                    fromOffsets: item.from,
                    toOffset: item.to
                ).map { source[$0] },
                "写回序列回放结果必须等于拖拽目标顺序"
            )
            XCTAssertEqual(replayed, item.expected)
        }
    }

    // MARK: - C. 批量移动

    func testBatchMoveUpdatesSourceAndTarget() {
        let result = MacPlaylistWindowRules.batchMove(
            source: ["a", "b", "c", "d"],
            selectedOffsets: [1, 3],
            target: ["x"]
        )
        XCTAssertEqual(result.source, ["a", "c"])
        XCTAssertEqual(result.target, ["x", "b", "d"])
    }

    func testBatchMoveEmptySelectionChangesNothing() {
        let result = MacPlaylistWindowRules.batchMove(source: ["a"], selectedOffsets: [], target: ["x"])
        XCTAssertEqual(result.source, ["a"])
        XCTAssertEqual(result.target, ["x"])
    }

    func testBatchMoveHandlesDuplicateTracksByPosition() {
        let result = MacPlaylistWindowRules.batchMove(
            source: ["dup", "dup", "other"],
            selectedOffsets: [0],
            target: []
        )
        XCTAssertEqual(result.source, ["dup", "other"])
        XCTAssertEqual(result.target, ["dup"])
    }

    func testBatchMoveIgnoresOutOfRangeOffsets() {
        let result = MacPlaylistWindowRules.batchMove(source: ["a"], selectedOffsets: [5], target: [])
        XCTAssertEqual(result.source, ["a"])
        XCTAssertEqual(result.target, [])
    }

    // MARK: - D. 只读兜底

    func testResolvedIndexFindsPlaylist() {
        XCTAssertEqual(
            MacPlaylistWindowRules.resolvedPlaylistIndex(slugs: ["one", "two"], slug: "two"),
            1
        )
    }

    func testDeletedPlaylistResolvesToNil() {
        XCTAssertNil(
            MacPlaylistWindowRules.resolvedPlaylistIndex(slugs: ["one", "two"], slug: "deleted"),
            "歌单被删 / slug 找不到 → 窗口进入 missing 空态"
        )
    }
}
