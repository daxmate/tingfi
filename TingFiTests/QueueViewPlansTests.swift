//
//  QueueViewPlansTests.swift
//  TingFiTests
//
//  Views/Shared/QueueViewPlans.swift 的防回归测试：拖排索引（含 currentIndex 三路追踪）、
//  封面预取邻居（空队列 / 单曲 / 越界 / 环绕）、歌单封面布局判定（四分支 + 优先级）。
//  外加两条「单一实现」契约：两个调用点必须走共享判定，禁止再手写第二份算式。
//
import Foundation
import Testing
@testable import TingFi

struct QueueViewPlansTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    // MARK: - A1 QueueMovePlan.move（队列拖动重排）

    @Test("源在目标前（非当前曲）：插入点 = destination - 1，当前曲不动")
    func moveDownKeepsCurrent() {
        // [A B C D E]，A(0) 拖到 destination 3 → 插到 2；当前曲 E(4) 不动
        let plan = QueueMovePlan.move(source: 0, destination: 3, currentIndex: 4, count: 5)
        #expect(plan == QueueMovePlan.Result(movedTo: 2, newCurrentIndex: 4))
    }

    @Test("源在目标后（非当前曲）：插入点 = destination，当前曲不动")
    func moveUpKeepsCurrent() {
        // [A B C D E]，D(3) 拖到 destination 1 → 插到 1；当前曲 A(0) 不动
        let plan = QueueMovePlan.move(source: 3, destination: 1, currentIndex: 0, count: 5)
        #expect(plan == QueueMovePlan.Result(movedTo: 1, newCurrentIndex: 0))
    }

    @Test("当前曲被向前拖：currentIndex 跟随到新位置")
    func movingCurrentForward() {
        // [A B C D E]，当前曲 C(2) 拖到最前 destination 0 → 插到 0
        let plan = QueueMovePlan.move(source: 2, destination: 0, currentIndex: 2, count: 5)
        #expect(plan == QueueMovePlan.Result(movedTo: 0, newCurrentIndex: 0))
    }

    @Test("当前曲被向后拖：currentIndex 跟随到新位置")
    func movingCurrentBackward() {
        // [A B C D E]，当前曲 B(1) 拖到 destination 4 → 插到 3
        let plan = QueueMovePlan.move(source: 1, destination: 4, currentIndex: 1, count: 5)
        #expect(plan == QueueMovePlan.Result(movedTo: 3, newCurrentIndex: 3))
    }

    @Test("当前曲被拖到末尾（destination == count）：仍落在最后一格")
    func movingCurrentToEnd() {
        // [A B C]，当前曲 A(0) 拖到末尾：List 报 destination == count(3) → 插到 2
        let plan = QueueMovePlan.move(source: 0, destination: 3, currentIndex: 0, count: 3)
        #expect(plan == QueueMovePlan.Result(movedTo: 2, newCurrentIndex: 2))
    }

    @Test("移动项从当前曲之前插到当前曲之后：currentIndex 前移 1")
    func itemMovedFromBeforeCurrentToAfter() {
        // [A B C(cur2) D E]，A(0) 拖到当前曲之后（destination 4 → 插到 3），
        // 阵列变 [B C D A E]：当前曲 2 → 1
        let plan = QueueMovePlan.move(source: 0, destination: 4, currentIndex: 2, count: 5)
        #expect(plan == QueueMovePlan.Result(movedTo: 3, newCurrentIndex: 1))
    }

    @Test("移动项从当前曲之后插到当前曲之前：currentIndex 后移 1")
    func itemMovedFromAfterCurrentToBefore() {
        // [A B(cur1) C D E]，E(4) 拖到最前 destination 0 → 插到 0；当前曲 1 → 2
        let plan = QueueMovePlan.move(source: 4, destination: 0, currentIndex: 1, count: 5)
        #expect(plan == QueueMovePlan.Result(movedTo: 0, newCurrentIndex: 2))
    }

    @Test("source == destination（原位放下）：没有可执行的移动")
    func sameIndexIsNoOp() {
        #expect(QueueMovePlan.move(source: 2, destination: 2, currentIndex: 2, count: 5) == nil)
        // List 拖到下一格（source + 1）同样是原位：remove 后再插回就是原数组
        #expect(QueueMovePlan.move(source: 2, destination: 3, currentIndex: 2, count: 5) == nil)
    }

    @Test("越界 / 空队列：一律 nil，不产生越界下标")
    func outOfBoundsIsNil() {
        #expect(QueueMovePlan.move(source: 5, destination: 0, currentIndex: 0, count: 5) == nil)
        #expect(QueueMovePlan.move(source: -1, destination: 0, currentIndex: 0, count: 5) == nil)
        #expect(QueueMovePlan.move(source: 0, destination: 6, currentIndex: 0, count: 5) == nil)
        #expect(QueueMovePlan.move(source: 0, destination: -1, currentIndex: 0, count: 5) == nil)
        #expect(QueueMovePlan.move(source: 0, destination: 0, currentIndex: 0, count: 0) == nil)
    }

    // MARK: - A1 QueueMovePlan.insertionIndex（歌单详情页：无当前曲概念）

    @Test("歌单落点与队列同口径（同一份索引数学）")
    func playlistInsertionMatchesQueueMath() {
        #expect(QueueMovePlan.insertionIndex(source: 0, destination: 3, count: 5) == 2)
        #expect(QueueMovePlan.insertionIndex(source: 3, destination: 1, count: 5) == 1)
        #expect(QueueMovePlan.insertionIndex(source: 1, destination: 5, count: 5) == 4)
        #expect(QueueMovePlan.insertionIndex(source: 5, destination: 0, count: 5) == nil)
        #expect(QueueMovePlan.insertionIndex(source: 0, destination: 6, count: 5) == nil)
        #expect(QueueMovePlan.insertionIndex(source: 0, destination: 0, count: 0) == nil)
    }

    @Test("歌单原位放下仍返回原位（保留原来的 reorder 写路径）")
    func playlistSameIndexReturnsItself() {
        #expect(QueueMovePlan.insertionIndex(source: 2, destination: 2, count: 5) == 2)
    }

    // MARK: - A2 QueueNeighbor（封面预取左右邻居）

    @Test("空队列：没有邻居")
    func neighborsOfEmptyQueue() {
        #expect(QueueNeighbor.previous(currentIndex: 0, count: 0) == nil)
        #expect(QueueNeighbor.next(currentIndex: 0, count: 0) == nil)
    }

    @Test("只有 1 首：环绕回到自身（与 QueueTargetIndex 一致，渲染门槛是 count > 1）")
    func neighborsOfSingleTrack() {
        #expect(QueueNeighbor.previous(currentIndex: 0, count: 1) == 0)
        #expect(QueueNeighbor.next(currentIndex: 0, count: 1) == 0)
    }

    @Test("中间位置：左右各取相邻下标")
    func neighborsInMiddle() {
        #expect(QueueNeighbor.previous(currentIndex: 2, count: 5) == 1)
        #expect(QueueNeighbor.next(currentIndex: 2, count: 5) == 3)
    }

    @Test("首尾环绕：第一首的上一首 = 最后一首，最后一首的下一首 = 第一首")
    func neighborsWrapAround() {
        #expect(QueueNeighbor.previous(currentIndex: 0, count: 5) == 4)
        #expect(QueueNeighbor.next(currentIndex: 4, count: 5) == 0)
        // 两首时两边都是对方
        #expect(QueueNeighbor.previous(currentIndex: 0, count: 2) == 1)
        #expect(QueueNeighbor.next(currentIndex: 1, count: 2) == 0)
    }

    @Test("currentIndex 越界 / 负数：不猜邻居")
    func neighborsOutOfBounds() {
        #expect(QueueNeighbor.previous(currentIndex: -1, count: 5) == nil)
        #expect(QueueNeighbor.next(currentIndex: -1, count: 5) == nil)
        #expect(QueueNeighbor.previous(currentIndex: 5, count: 5) == nil)
        #expect(QueueNeighbor.next(currentIndex: 5, count: 5) == nil)
        #expect(QueueNeighbor.next(currentIndex: 99, count: 5) == nil)
    }

    // MARK: - A3 PlaylistCoverLayout（封面布局判定，四分支 + 优先级）

    @Test("有自定义封面：优先级最高（哪怕 0 首）")
    func coverLayoutCustomWins() {
        #expect(PlaylistCoverLayout.decide(customCover: true, trackCount: 0) == .custom)
        #expect(PlaylistCoverLayout.decide(customCover: true, trackCount: 9) == .custom)
    }

    @Test("无自定义封面：≥4 首 2x2、1-3 首单图、0 首图标")
    func coverLayoutByTrackCount() {
        #expect(PlaylistCoverLayout.decide(customCover: false, trackCount: 0) == .empty)
        #expect(PlaylistCoverLayout.decide(customCover: false, trackCount: 1) == .single)
        #expect(PlaylistCoverLayout.decide(customCover: false, trackCount: 3) == .single)
        #expect(PlaylistCoverLayout.decide(customCover: false, trackCount: 4) == .quad)
        #expect(PlaylistCoverLayout.decide(customCover: false, trackCount: 20) == .quad)
    }

    // MARK: - 单一实现契约（禁止第二份手写）

    @Test("两个封面调用点都走 PlaylistCoverLayout.decide，且各只有一处调用")
    func coverDecisionHasSingleSource() throws {
        let files = [
            "TingFi/Views/Playlists/PlaylistDetailScreen.swift",
            "TingFi/Views/Playlists/PlaylistCardView.swift",
        ]
        for file in files {
            let source = try String(
                contentsOf: Self.repoRoot.appendingPathComponent(file),
                encoding: .utf8
            )
            #expect(source.contains("PlaylistCoverLayout.decide("), "\(file) 未调用共享判定")
            let calls = source.components(separatedBy: "PlaylistCoverLayout.decide(").count - 1
            #expect(calls == 1, "\(file) 的判定调用应只有 1 处，实际 \(calls)")
        }
    }

    @Test("两个拖排调用点都不再手写 destination - 1")
    func queueReorderHasSingleSource() throws {
        let files = [
            "TingFi/Views/Player/QueueManagementView.swift",
            "TingFi/Views/Playlists/PlaylistDetailScreen.swift",
        ]
        for file in files {
            let source = try String(
                contentsOf: Self.repoRoot.appendingPathComponent(file),
                encoding: .utf8
            )
            #expect(!source.contains("destination - 1"), "\(file) 仍有手写落点算式")
        }
    }
}
