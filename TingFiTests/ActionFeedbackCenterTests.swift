//
//  ActionFeedbackCenterTests.swift
//  TingFiTests
//
//  批 5（2026-12-08）：通用动作反馈的条目 / 语气 / 计时契约。
//
//  口径：中心只带事实（`ActionFeedbackItem`），图标 / 着色由呈现层映射；
//  成功与失败各自有停留时长，连续调用必须重置上一轮计时（否则上一轮的隐藏
//  会把最新一条提前清掉）。测试注入毫秒级时长，不真等 2 / 3 秒。
//

import Testing
@testable import TingFi

@MainActor
struct ActionFeedbackCenterTests {
    @Test("didSucceed 置 success 条目")
    func didSucceedSetsSuccessItem() {
        let center = ActionFeedbackCenter(
            successHideNanoseconds: 50_000_000,
            failureHideNanoseconds: 50_000_000
        )
        center.didSucceed("done")
        #expect(center.active == .message(tone: .success, text: "done"))
    }

    @Test("didFail 置 failure 条目")
    func didFailSetsFailureItem() {
        let center = ActionFeedbackCenter(
            successHideNanoseconds: 50_000_000,
            failureHideNanoseconds: 50_000_000
        )
        center.didFail("failed")
        #expect(center.active == .message(tone: .failure, text: "failed"))
    }

    @Test("滑动操作语义与条目不变")
    func trackActionItemsUnchanged() {
        let center = ActionFeedbackCenter(
            successHideNanoseconds: 50_000_000,
            failureHideNanoseconds: 50_000_000
        )
        center.didPlayNext()
        #expect(center.active == .trackAction(.playNext))
        center.didAddToQueue()
        #expect(center.active == .trackAction(.addToQueue))
    }

    @Test("连续调用重置隐藏计时（不被上一轮提前清空）")
    func consecutiveCallsResetHideTimer() async throws {
        // 成功 30ms：若第二个条目没有重置计时，上一轮会在 30ms 后把 active 清空。
        let center = ActionFeedbackCenter(
            successHideNanoseconds: 30_000_000,
            failureHideNanoseconds: 2_000_000_000
        )
        center.didSucceed("first")
        try await Task.sleep(nanoseconds: 100_000_000)
        center.didFail("second")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(center.active == .message(tone: .failure, text: "second"))
    }

    @Test("到点自动隐藏")
    func autoHidesAfterDuration() async throws {
        let center = ActionFeedbackCenter(
            successHideNanoseconds: 30_000_000,
            failureHideNanoseconds: 30_000_000
        )
        center.didSucceed("brief")
        #expect(center.active != nil)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(center.active == nil)
    }
}
