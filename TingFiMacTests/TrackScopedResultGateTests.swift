//
//  TrackScopedResultGateTests.swift
//  TingFiMacTests
//
//  切歌异步写回守卫的确定性单测（XCTest，macOS CI job 执行）：
//  1. 核心判定链：陈旧结果（含 nil）不得覆盖当前曲目，当前曲目的结果（含 nil = 清空）必须写回；
//  2. 形状契约：播放页 .task 走共享守卫，五处封面取数（播放页 / 玻璃 / 迷你窗 / sheet / 设置窗）
//     都走 TrackScopedResultGate 唯一入口，禁止裸 guard 第二实现。
//  生产实现：TingFi/Mac/TrackScopedResultGate.swift（测试不复制判定公式）。
//

import Foundation
import XCTest

final class TrackScopedResultGateTests: XCTestCase {
    /// 模拟视图里的「已显示封面 + 所属曲目」状态；写回规则只有一行：gate.accepts 通过才写。
    private struct DisplayedArtwork {
        var image: String?
        var trackId: String?

        mutating func receive(_ result: String?, from gate: TrackScopedResultGate, currentTrackId: String?) {
            guard gate.accepts(currentTrackId: currentTrackId) else { return }
            image = result
            trackId = gate.trackId
        }
    }

    // MARK: - 核心判定

    func testSameTrackIsAccepted() {
        let gate = TrackScopedResultGate(trackId: "track-A")
        XCTAssertTrue(gate.accepts(currentTrackId: "track-A"), "当前曲目仍是发起时那首 → 接受")
    }

    func testOtherTrackIsRejected() {
        let gate = TrackScopedResultGate(trackId: "track-A")
        XCTAssertFalse(gate.accepts(currentTrackId: "track-B"), "切到新曲目后旧曲目结果必须丢弃")
    }

    func testNilCurrentTrackIsRejected() {
        let gate = TrackScopedResultGate(trackId: "track-A")
        XCTAssertFalse(gate.accepts(currentTrackId: nil), "当前无展示曲目 → 任何在途结果都不接受")
    }

    // MARK: - 封面写回行为

    func testStaleImageDoesNotOverwriteNewTrackArtwork() {
        var state = DisplayedArtwork(image: "cover-B", trackId: "track-B")
        let staleGate = TrackScopedResultGate(trackId: "track-A")

        state.receive("cover-A", from: staleGate, currentTrackId: "track-B")

        XCTAssertEqual(state.image, "cover-B", "旧曲目的封面不得覆盖新曲目已显示的封面")
        XCTAssertEqual(state.trackId, "track-B", "曲目键也不得被旧任务改写")
    }

    func testStaleNilDoesNotClearNewTrackArtwork() {
        var state = DisplayedArtwork(image: "cover-B", trackId: "track-B")
        let staleGate = TrackScopedResultGate(trackId: "track-A")

        state.receive(nil, from: staleGate, currentTrackId: "track-B")

        XCTAssertEqual(state.image, "cover-B", "旧曲目取不到图（nil）不得清掉新曲目封面")
        XCTAssertEqual(state.trackId, "track-B")
    }

    func testStaleResultIsDroppedWhenCurrentTrackBecomesNil() {
        var state = DisplayedArtwork(image: nil, trackId: nil)
        let staleGate = TrackScopedResultGate(trackId: "track-A")

        state.receive("cover-A", from: staleGate, currentTrackId: nil)

        XCTAssertNil(state.image, "无展示曲目时旧任务结果不得把封面写回来")
        XCTAssertNil(state.trackId)
    }

    func testCurrentTrackImageApplies() {
        var state = DisplayedArtwork(image: nil, trackId: nil)
        let gate = TrackScopedResultGate(trackId: "track-B")

        state.receive("cover-B", from: gate, currentTrackId: "track-B")

        XCTAssertEqual(state.image, "cover-B", "当前曲目的封面正常显示")
        XCTAssertEqual(state.trackId, "track-B")
    }

    func testCurrentTrackNilClearsPreviousArtwork() {
        var state = DisplayedArtwork(image: "cover-A", trackId: "track-A")
        let gate = TrackScopedResultGate(trackId: "track-B")

        state.receive(nil, from: gate, currentTrackId: "track-B")

        XCTAssertNil(state.image, "当前曲目无封面 → 清掉旧图显示占位")
        XCTAssertEqual(state.trackId, "track-B", "曲目键更新为当前曲目")
    }

    /// 典型竞态时序：A 任务先发起并挂起 → 切到 B 且 B 的结果先回来 → A 恢复后到达。
    func testLateOldTaskAfterNewTrackLoadedCannotOverride() {
        var state = DisplayedArtwork(image: "cover-B", trackId: "track-B")
        let taskA = TrackScopedResultGate(trackId: "track-A")
        let taskB = TrackScopedResultGate(trackId: "track-B")

        state.receive("cover-A", from: taskA, currentTrackId: "track-B")
        XCTAssertEqual(state.image, "cover-B", "新曲目结果先到后，旧任务迟到结果被丢弃")

        state.receive("cover-B-refreshed", from: taskB, currentTrackId: "track-B")
        XCTAssertEqual(state.image, "cover-B-refreshed", "当前曲目的后续结果仍正常应用")
    }

    // MARK: - 形状契约：唯一入口与接线

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testTrackFollowUsesSharedGateAtEveryAwait() throws {
        let source = try readSource("TingFi/Mac/MacPlayerView+TrackFollow.swift")
        let gateCount = source.components(separatedBy: "TrackScopedResultGate(trackId:").count - 1
        let acceptCount = source.components(separatedBy: "gate.accepts(currentTrackId:").count - 1
        XCTAssertGreaterThanOrEqual(gateCount, 3, "三处异步入口（切歌加载 / 封面刷新通知 / 重取歌词）都要建 gate")
        XCTAssertGreaterThanOrEqual(acceptCount, 4, "封面 / 歌词 / 刷新通知 / 重取歌词每个 await 后都要复核")
        XCTAssertFalse(
            source.contains("artwork = await") || source.contains("lyrics = await"),
            "禁止跳过守卫把 await 结果直接赋给 @State"
        )
    }

    func testPlayerViewTaskCallsGuardedLoader() throws {
        let source = try readSource("TingFi/Mac/MacPlayerView.swift")
        XCTAssertTrue(
            source.contains(".task(id: displayTrack?.stableId)") && source.contains("await loadDisplayTrack()"),
            "播放页展示曲目变化必须走 loadDisplayTrack（内含共享守卫）"
        )
        XCTAssertFalse(
            source.contains("artwork = await services.artworkManager.getArtwork"),
            "MacPlayerView 不得内联无守卫的封面取数"
        )
    }

    func testAllArtworkConsumersShareSingleGate() throws {
        let consumers = [
            "TingFi/Mac/MacPlayerView+TrackFollow.swift",
            "TingFi/Mac/MacLibraryView.swift",
            "TingFi/Mac/MacMiniPlayerCard.swift",
            "TingFi/Mac/MacSheetGlass.swift",
            "TingFi/Mac/MacSettingsWindowGlass.swift",
        ]
        for path in consumers {
            let source = try readSource(path)
            XCTAssertTrue(
                source.contains("TrackScopedResultGate(trackId:"),
                "\(path) 必须复用 TrackScopedResultGate 唯一入口"
            )
            XCTAssertTrue(
                source.contains("gate.accepts(currentTrackId:"),
                "\(path) 必须在 await 后复核当前曲目"
            )
        }
    }
}
