//
//  TimeABLoopTests.swift
//  TingFiTests
//
//  B19 时间 AB 循环（TimeABLoop / TimeABLoopCoordinator）纯逻辑测试：
//    - 区间判定 [A, B)、非法参数（A>B / A==B / 负数 / 非有限值）
//    - 到点回跳目标、seek 在途防重复、连续失败自动停用
//    - 清除 / 开关 / 切歌绑定
//    - 与跟唱行号 AB 共存：让位但不互相清空
//    - 播放器门面：set / clear / enabled 的引擎级接线
//
//  注意：#expect 会把表达式包进不可变闭包，mutating 方法必须先求值到局部变量。
//
import Foundation
import Testing

@testable import TingFi

struct TimeABLoopTests {
    // MARK: - 区间

    @Test func intervalIsHalfOpen() throws {
        let loop = try #require(TimeABLoop(start: 10, end: 20))
        #expect(!loop.contains(9.99))
        #expect(loop.contains(10))
        #expect(loop.contains(19.999))
        #expect(!loop.contains(20))
        #expect(loop.duration == 10)
        #expect(loop.shouldLoop(at: 20))
        #expect(!loop.shouldLoop(at: 19.9))
    }

    @Test func invalidIntervalsAreRejected() {
        #expect(TimeABLoop(start: 20, end: 10) == nil)   // A > B
        #expect(TimeABLoop(start: 10, end: 10) == nil)   // A == B
        #expect(TimeABLoop(start: -1, end: 10) == nil)   // 负起点
        #expect(TimeABLoop(start: .nan, end: 10) == nil)
        #expect(TimeABLoop(start: 0, end: .infinity) == nil)
        #expect(TimeABLoop(start: 0, end: 0.001) != nil)
    }

    // MARK: - 状态机

    @Test func coordinatorReturnsStartAtEnd() throws {
        var coordinator = TimeABLoopCoordinator()
        let set = coordinator.setLoop(start: 5, end: 8, trackId: "t1")
        #expect(set)

        let beforeEnd = coordinator.seekTargetIfNeeded(at: 7.9, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(beforeEnd == nil)
        let atEnd = coordinator.seekTargetIfNeeded(at: 8, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(atEnd == 5)
        // 在途期间重复 tick 不再触发
        let inFlight = coordinator.seekTargetIfNeeded(at: 8.2, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(inFlight == nil)

        coordinator.completeJump(at: 5)
        #expect(coordinator.consecutiveFailures == 0)
        let afterSuccess = coordinator.seekTargetIfNeeded(at: 5.3, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(afterSuccess == nil)
    }

    @Test func invalidSetKeepsPreviousState() throws {
        var coordinator = TimeABLoopCoordinator()
        let first = coordinator.setLoop(start: 1, end: 2, trackId: "t1")
        #expect(first)
        let invalid = coordinator.setLoop(start: 3, end: 2, trackId: "t1")
        #expect(!invalid)
        #expect(coordinator.loop == TimeABLoop(start: 1, end: 2))
    }

    @Test func clearStopsLooping() {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 2, trackId: "t1")
        coordinator.clear()
        #expect(coordinator.loop == nil)
        let target = coordinator.seekTargetIfNeeded(at: 100, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(target == nil)
    }

    @Test func disabledLoopKeepsRangeAndResumes() throws {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 2, trackId: "t1")
        coordinator.setEnabled(false)
        #expect(coordinator.loop != nil)
        let whileDisabled = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(whileDisabled == nil)

        coordinator.setEnabled(true)
        let resumed = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(resumed == 1)
    }

    @Test func trackChangeInvalidatesOldRange() throws {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 2, trackId: "t1")
        let otherTrack = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "t2", karaokeLineLoopActive: false)
        #expect(otherTrack == nil)
        let sameTrack = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(sameTrack == 1)
    }

    @Test func unboundRangeAppliesToAnyTrack() throws {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 2, trackId: nil)
        let target = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "whatever", karaokeLineLoopActive: false)
        #expect(target == 1)
    }

    @Test func repeatedFailuresDisableLoopButKeepRange() throws {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 5, trackId: "t1")

        for _ in 0 ..< TimeABLoopCoordinator.maxConsecutiveFailures {
            let target = coordinator.seekTargetIfNeeded(at: 6, currentTrackId: "t1", karaokeLineLoopActive: false)
            #expect(target == 1)
            // seek 没生效：时间仍在 B 点之后
            coordinator.completeJump(at: 6)
        }

        #expect(!coordinator.isEnabled)
        #expect(coordinator.loop != nil)
        let disabled = coordinator.seekTargetIfNeeded(at: 6, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(disabled == nil)
    }

    @Test func successResetsFailureCount() throws {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 5, trackId: "t1")

        let first = coordinator.seekTargetIfNeeded(at: 6, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(first == 1)
        coordinator.completeJump(at: 6)
        #expect(coordinator.consecutiveFailures == 1)

        let second = coordinator.seekTargetIfNeeded(at: 6, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(second == 1)
        coordinator.completeJump(at: 1) // seek 成功
        #expect(coordinator.consecutiveFailures == 0)
        #expect(coordinator.isEnabled)
    }

    // MARK: - 与跟唱共存

    @Test func karaokeLineLoopYieldsButKeepsTimeRange() throws {
        var coordinator = TimeABLoopCoordinator()
        _ = coordinator.setLoop(start: 1, end: 2, trackId: "t1")

        // 跟唱行号循环生效：时间循环让位
        let yielded = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "t1", karaokeLineLoopActive: true)
        #expect(yielded == nil)
        #expect(coordinator.loop == TimeABLoop(start: 1, end: 2))

        // 退出跟唱后按原区间继续
        let resumed = coordinator.seekTargetIfNeeded(at: 5, currentTrackId: "t1", karaokeLineLoopActive: false)
        #expect(resumed == 1)
    }

    @Test func coexistencePolicyOnlyActiveWhenBothConditionsHold() {
        #expect(TimeABLoopCoexistence.karaokeLineLoopActive(isKaraokeOn: true, hasKaraokeABLoop: true))
        #expect(!TimeABLoopCoexistence.karaokeLineLoopActive(isKaraokeOn: true, hasKaraokeABLoop: false))
        #expect(!TimeABLoopCoexistence.karaokeLineLoopActive(isKaraokeOn: false, hasKaraokeABLoop: true))
    }

    // MARK: - 播放器门面

    @Test @MainActor func engineFacadeSetsClearsAndToggles() {
        let engine = PlayerEngine.shared
        engine.clearTimeABLoop()

        let invalid = engine.setTimeABLoop(start: 10, end: 5)
        #expect(!invalid)
        #expect(engine.timeABLoop == nil)

        let valid = engine.setTimeABLoop(start: 10, end: 15)
        #expect(valid)
        #expect(engine.timeABLoop == TimeABLoop(start: 10, end: 15))
        #expect(engine.isTimeABLoopEnabled)

        engine.setTimeABLoopEnabled(false)
        #expect(!engine.isTimeABLoopEnabled)
        engine.setTimeABLoopEnabled(true)

        engine.clearTimeABLoop()
        #expect(engine.timeABLoop == nil)
        #expect(engine.timeABLoopTrackId == nil)
    }

    @Test @MainActor func engineTickWithoutLoopIsNoOp() async {
        let engine = PlayerEngine.shared
        engine.clearTimeABLoop()
        await engine.applyTimeABLoopIfNeeded()
        #expect(engine.timeABLoop == nil)

        // 区间未到 B 点：tick 不改状态
        #expect(engine.setTimeABLoop(start: 100, end: 200))
        await engine.applyTimeABLoopIfNeeded()
        #expect(engine.timeABLoop == TimeABLoop(start: 100, end: 200))
        engine.clearTimeABLoop()
    }
}
