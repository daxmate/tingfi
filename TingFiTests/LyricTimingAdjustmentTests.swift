//
//  LyricTimingAdjustmentTests.swift
//  TingFiTests
//
//  T3.1 调整态纯逻辑：拖动换算 / 量化 / 夹紧 / 试听范围 / 循环判据 / 预览解算。
//
//  口径来源：任务包 §3.2（拖动）、§3.4（试听）、§4B（预览 helper）。
//  每条断言都对应一个可注入的反向改动（见任务报告的反向验证清单）。
//

import CoreGraphics
import Foundation
import Testing

@testable import TingFi

@Suite("LyricTimingAdjustment：拖动 / 试听 / 预览")
struct LyricTimingAdjustmentTests {
    // MARK: - 夹具

    private func makeLines(_ timestamps: [TimeInterval]) -> [LyricsLine] {
        timestamps.enumerated().map { index, ts in
            LyricsLine(timestamp: ts, text: "line \(index)")
        }
    }

    // MARK: - 拖动方向与步进

    @Test("方向：上拖（负位移）= 提前，下拖（正位移）= 延后")
    func dragDirection() {
        // 0.1 步进的浮点有尾巴（30pt → 0.30000000000000004），一律用容差比较
        #expect(abs(LyricTimingAdjustment.dragDelta(translationHeight: -30) + 0.3) < 0.0001)
        #expect(abs(LyricTimingAdjustment.dragDelta(translationHeight: 30) - 0.3) < 0.0001)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 0) == 0)
    }

    @Test("换算：1pt = 0.01s；量化到 0.1s；夹 ±5s")
    func dragScaleAndQuantize() {
        #expect(LyricTimingAdjustment.secondsPerPoint == 0.01)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 1) == 0)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 4) == 0)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 5) == 0.1)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 900) == 5.0)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: -900) == -5.0)
    }

    @Test("已有偏移 + 拖动预览 → 量化后的合成值")
    func combinedValue() {
        #expect(LyricTimingAdjustment.combined(committed: 0.3, preview: 0.1) == 0.4)
        #expect(LyricTimingAdjustment.combined(committed: 0.3, preview: -0.1) == 0.2)
        #expect(LyricTimingAdjustment.combined(committed: 4.9, preview: 0.5) == 5.0)
    }

    // MARK: - 试听范围

    @Test("首行：起点夹到 0（不出现负时间）")
    func auditionRangeFirstLine() throws {
        let lines = makeLines([0.2, 3.0])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 0))
        #expect(range.start == 0)
        // end = min(next 3.0 - 0.2, 0.2 + 6) = 2.8；且 ≥ start + 1
        #expect(abs(range.end - 2.8) < 0.0001)
    }

    @Test("末行：无下一行 → line.start + 5")
    func auditionRangeLastLine() throws {
        let lines = makeLines([2.0, 10.0])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 1))
        #expect(range.start == 9.5)
        #expect(range.end == 15.0)
    }

    @Test("相邻行很密：end 让到下一行之前，且不少于 1 秒")
    func auditionRangeShortGap() throws {
        let lines = makeLines([1.0, 1.2])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 0))
        #expect(range.start == 0.5)
        // next - 0.2 = 1.0 < start + 1.0 = 1.5 → 兜底到 1.5
        #expect(abs(range.end - 1.5) < 0.0001)
    }

    @Test("长句：最多跨到 line.start + 6")
    func auditionRangeMaximumSpan() throws {
        let lines = makeLines([3.0, 60.0])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 0))
        #expect(range.start == 2.5)
        #expect(abs(range.end - 9.0) < 0.0001)
    }

    @Test("无时间戳 / 越界 → 不可试听")
    func auditionRangeUnavailable() {
        let lines = [LyricsLine(timestamp: nil, text: "x")]
        #expect(LyricTimingAdjustment.auditionRange(lines: lines, index: 0) == nil)
        #expect(LyricTimingAdjustment.auditionRange(lines: lines, index: 3) == nil)
        #expect(LyricTimingAdjustment.auditionRange(lines: [], index: 0) == nil)
    }

    @Test("循环判据：到 end − 0.05 才回跳")
    func shouldLoopBoundary() {
        let range = LyricAuditionRange(start: 1.0, end: 3.0)
        #expect(!LyricTimingAdjustment.shouldLoop(time: 2.8, range: range))
        #expect(!LyricTimingAdjustment.shouldLoop(time: 2.94, range: range))
        #expect(LyricTimingAdjustment.shouldLoop(time: 2.95, range: range))
        #expect(LyricTimingAdjustment.shouldLoop(time: 3.2, range: range))
    }

    // MARK: - 预览解算

    @Test("本行范围：预览只动目标行")
    func previewMovesOnlyTargetLine() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: [:],
            songOffset: 0,
            scope: .line,
            targetIndex: 1,
            previewDelta: 0.5
        )
        #expect(preview[0].timestamp == 1.0)
        #expect(abs((preview[1].timestamp ?? 0) - 3.5) < 0.0001)
        #expect(preview[2].timestamp == 5.0)
    }

    @Test("整首范围：预览平移所有行")
    func previewMovesAllLines() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: [:],
            songOffset: 0,
            scope: .song,
            targetIndex: 0,
            previewDelta: 0.4
        )
        let stamps = preview.compactMap(\.timestamp)
        #expect(stamps.count == 3)
        for (actual, expected) in zip(stamps, [1.4, 3.4, 5.4]) {
            #expect(abs(actual - expected) < 0.0001)
        }
    }

    @Test("整首范围：负方向夹紧到最早一行 = 0（预览与生效一致）")
    func previewClampsSongShift() {
        let lines = makeLines([0.3, 2.0])
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: [:],
            songOffset: 0,
            scope: .song,
            targetIndex: 0,
            previewDelta: -3.0
        )
        #expect(preview[0].timestamp == 0)
        #expect(abs((preview[1].timestamp ?? 0) - 1.7) < 0.0001)
    }

    @Test("预览叠加已提交的两层偏移（本行 / 整首都不丢）")
    func previewKeepsCommittedOffsets() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let keys = LyricLineOffsetResolution.keys(for: lines)
        let committed = [keys[2].storageKey: 0.4]
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: committed,
            songOffset: -0.1,
            scope: .line,
            targetIndex: 0,
            previewDelta: 0.2
        )
        #expect(abs((preview[0].timestamp ?? 0) - 1.1) < 0.0001)
        #expect(abs((preview[1].timestamp ?? 0) - 2.9) < 0.0001)
        #expect(abs((preview[2].timestamp ?? 0) - 5.3) < 0.0001)
    }

    @Test("零预览 = 只套已提交值（松手后画面不跳）")
    func zeroPreviewEqualsCommitted() {
        let lines = makeLines([1.0, 3.0])
        let keys = LyricLineOffsetResolution.keys(for: lines)
        let committed = [keys[0].storageKey: 0.3]
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: committed,
            songOffset: 0.2,
            scope: .line,
            targetIndex: 0,
            previewDelta: 0
        )
        let reference = LyricTimingAdjustment.adjustedLines(
            lines,
            lineOffsets: committed,
            songOffset: 0.2
        )
        #expect(preview.map(\.timestamp) == reference.map(\.timestamp))
    }

    @Test("整首提交值：夹紧基线只含逐行偏移（最早 2s、已提交 -1、再拖 -1 → -2）")
    func committedSongOffsetUsesLineOnlyBaseline() {
        // 原始最早 1s，行偏移 +1 → 行偏移后最早 2s
        let raw = makeLines([1.0, 4.0])
        let keys = LyricLineOffsetResolution.keys(for: raw)
        let lineAdjusted = LyricLineOffsetResolution.adjustedLines(
            raw,
            offsets: [keys[0].storageKey: 1.0]
        )
        #expect(abs((lineAdjusted[0].timestamp ?? 0) - 2.0) < 0.0001)

        let value = LyricTimingAdjustment.committedSongOffset(
            base: -1,
            delta: -1,
            lineAdjustedLines: lineAdjusted
        )
        #expect(abs(value + 2) < 0.0001, "2 + (-2) = 0，正好贴到最早一行")

        // 旧实现（拿已套整首偏移的行做基线）会被提前夹住：最早 1 → 只到 -1
        let songApplied = LyricSongOffsetResolution.adjustedLines(lineAdjusted, offset: -1)
        let legacy = LyricSongOffsetResolution.clamped(
            LyricSongOffsetResolution.quantize(-1 + -1),
            lines: songApplied
        )
        #expect(abs(legacy + 1) < 0.0001, "反例：错误基线把可达范围压窄 1s")

        // 再往负拖只剩 0 这条硬边界
        let beyond = LyricTimingAdjustment.committedSongOffset(
            base: value,
            delta: -1,
            lineAdjustedLines: lineAdjusted
        )
        #expect(abs(beyond + 2) < 0.0001)
    }

    @Test("整首提交值：±5s 约定范围优先（最早 20s、已提交 -3、再拖 -5 → -5）")
    func committedSongOffsetPrefersMagnitudeRange() {
        let lines = makeLines([20.0, 40.0])
        let value = LyricTimingAdjustment.committedSongOffset(
            base: -3,
            delta: -5,
            lineAdjustedLines: lines
        )
        #expect(abs(value + 5) < 0.0001, "范围优先：最早 20s 也不允许 -8")

        let positive = LyricTimingAdjustment.committedSongOffset(
            base: 4.0,
            delta: 1.0,
            lineAdjustedLines: lines
        )
        #expect(abs(positive - 5.0) < 0.0001)
    }

    @Test("整首提交值：最早行边界更严时按边界收窄（最早 0.5s、拖 -2 → -0.5）")
    func committedSongOffsetLineBoundaryWins() {
        let lines = makeLines([0.5, 3.0])
        let value = LyricTimingAdjustment.committedSongOffset(
            base: 0,
            delta: -2,
            lineAdjustedLines: lines
        )
        #expect(abs(value + 0.5) < 0.0001)
    }

    @Test("越界目标行 / 空行数组 → 原样返回（不崩）")
    func previewInvalidTargetIsIdentity() {
        let lines = makeLines([1.0, 2.0])
        for scope in LyricAdjustScope.allCases {
            let preview = LyricTimingAdjustment.previewLines(
                lines: lines,
                lineOffsets: [:],
                songOffset: 0,
                scope: scope,
                targetIndex: 9,
                previewDelta: 0.5
            )
            #expect(preview == lines)
        }
        #expect(
            LyricTimingAdjustment.previewLines(
                lines: [],
                lineOffsets: [:],
                songOffset: 0,
                scope: .song,
                targetIndex: 0,
                previewDelta: 0.5
            ).isEmpty
        )
    }

    @Test("范围枚举：本地化 key 与 case 一一对应")
    func scopeTitles() {
        #expect(LyricAdjustScope.line.titleKey == "lyrics_adjust_scope_line")
        #expect(LyricAdjustScope.song.titleKey == "lyrics_adjust_scope_song")
        #expect(LyricAdjustScope.allCases.count == 2)
    }
}
