//
//  LyricKaraokeProgressTests.swift
//  TingFiTests
//
//  逐字高亮进度纯函数：早 / 中 / 晚、空、单字、重复时间、乱序保护。
//

import Foundation
import Testing

@testable import TingFi

struct LyricKaraokeProgressTests {
    /// 由 start 列表造 timings（end 只是占位，不参与 filledCount）。
    private func timings(_ starts: [TimeInterval]) -> [LyricCharTiming] {
        starts.map { LyricCharTiming(start: $0, end: $0 + 0.1) }
    }

    @Test("空 timings → nil（调用方回退普通整行渲染）")
    func emptyTimings() {
        #expect(LyricKaraokeProgress.filledCount(time: 1.0, timings: []) == nil)
    }

    @Test("时间早于首字 → 0")
    func beforeFirstChar() {
        let line = timings([1.0, 1.2, 1.4])
        #expect(LyricKaraokeProgress.filledCount(time: 0.99, timings: line) == 0)
    }

    @Test("行中：只数已开始的字（start 相等算已开始）")
    func midLine() {
        let line = timings([1.0, 1.2, 1.4])
        #expect(LyricKaraokeProgress.filledCount(time: 1.0, timings: line) == 1)
        #expect(LyricKaraokeProgress.filledCount(time: 1.3, timings: line) == 2)
        #expect(LyricKaraokeProgress.filledCount(time: 1.399, timings: line) == 2)
    }

    @Test("时间晚于末字 → count")
    func afterLastChar() {
        let line = timings([1.0, 1.2, 1.4])
        #expect(LyricKaraokeProgress.filledCount(time: 1.4, timings: line) == 3)
        #expect(LyricKaraokeProgress.filledCount(time: 99, timings: line) == 3)
    }

    @Test("单字：首尾边界各一格")
    func singleChar() {
        let line = timings([2.0])
        #expect(LyricKaraokeProgress.filledCount(time: 0, timings: line) == 0)
        #expect(LyricKaraokeProgress.filledCount(time: 2.0, timings: line) == 1)
        #expect(LyricKaraokeProgress.filledCount(time: 3.0, timings: line) == 1)
    }

    @Test("重复时间：同一时刻一起点亮")
    func duplicateStarts() {
        let line = timings([1.0, 1.0, 1.0, 1.5])
        #expect(LyricKaraokeProgress.filledCount(time: 0.9, timings: line) == 0)
        #expect(LyricKaraokeProgress.filledCount(time: 1.0, timings: line) == 3)
        #expect(LyricKaraokeProgress.filledCount(time: 1.5, timings: line) == 4)
    }

    @Test("乱序保护：start 倒退时按前缀取 max，不跳字挖洞")
    func outOfOrderStarts() {
        // 数据异常（start 非单调）：第 0 字 1.0，第 1 字 0.3，第 2 字 0.6。
        let line = timings([1.0, 0.3, 0.6])
        // 0.5：只有第 1 字开始 → 前缀语义 = 前两个字都算已唱。
        #expect(LyricKaraokeProgress.filledCount(time: 0.5, timings: line) == 2)
        // 0.9：第 1、2 字已开始 → 前缀语义 = 整行已唱（不因第 0 字 start 更大而回退）。
        #expect(LyricKaraokeProgress.filledCount(time: 0.9, timings: line) == 3)
        // 0.1：没有任何字开始。
        #expect(LyricKaraokeProgress.filledCount(time: 0.1, timings: line) == 0)
    }
}
