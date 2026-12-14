//
//  LyricTimingAdjustment.swift
//  TingFi
//
//  歌词时间轴「拖动微调 + 循环试听」的**纯逻辑**（双端共享，不 import SwiftUI）。
//
//  职责边界：
//   · 拖动位移 → 增量换算、量化、夹紧（常量复用 LyricLineOffsetResolution，不重复定义 0.1 / 5.0）
//   · 预览行解算（本行 / 整首两种 scope）—— 视图里禁止再手写夹紧逻辑
//   · 循环试听范围与「该不该回到起点」判据
//
//  叠加顺序（与消费点一致、固定）：
//     先 LyricLineOffsetStore.adjustedLines（逐行），再 LyricSongOffsetStore.adjustedLines（整首）。
//
// target: 双端共享（iOS + TingFiMac）
//

import CoreGraphics
import Foundation

// MARK: - 调整范围

/// 调整面板的分段范围：本行 / 整首。
enum LyricAdjustScope: String, CaseIterable, Sendable {
    /// 只改目标行（邻行约束沿用 LyricLineOffsetResolution.adjustedLines 的夹紧规则）。
    case line
    /// 整首平移（负方向夹紧到「最早一行不早于 0」）。
    case song

    /// 分段控件文案 key（本地化唯一入口，视图不写字面量）。
    var titleKey: String {
        switch self {
        case .line: return "lyrics_adjust_scope_line"
        case .song: return "lyrics_adjust_scope_song"
        }
    }
}

// MARK: - 试听范围

/// 循环试听区间（歌词轴时间）。
struct LyricAuditionRange: Equatable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
}

// MARK: - 纯解算

/// 拖动 / 试听的全部换算（纯函数，可单测）。
enum LyricTimingAdjustment {
    /// 拖动 1pt 对应的秒数（上拖 translation.height 为负 = 提前，下拖为正 = 延后）。
    static let secondsPerPoint: TimeInterval = 0.01
    /// 试听范围最多跨到目标行起点后多少秒（长句 / 无下一行时的兜底上限）。
    static let auditionMaximumSpan: TimeInterval = 6.0
    /// 无下一行时的试听时长。
    static let auditionTailSpan: TimeInterval = 5.0
    /// 试听起点相对目标行起点提前多少秒（留出起唱前的呼吸）。
    static let auditionLeadIn: TimeInterval = 0.5
    /// 到下一行前预留多少秒收尾（不吞掉下一句的起唱）。
    static let auditionNextLineGap: TimeInterval = 0.2
    /// 试听区间最短时长（保证循环真的听得见）。
    static let auditionMinimumSpan: TimeInterval = 1.0
    /// 循环回跳判据：歌词轴时间 ≥ end − 该值 → seek 回 start。
    static let loopTolerance: TimeInterval = 0.05

    /// 拖动位移 → 增量（量化到 0.1s、夹 ±5s）。
    static func dragDelta(translationHeight: CGFloat) -> TimeInterval {
        LyricLineOffsetResolution.quantize(TimeInterval(translationHeight) * secondsPerPoint)
    }

    /// 展示 / 提交用的合成值：已提交值 + 拖动预览增量（量化后）。
    static func combined(committed: TimeInterval, preview: TimeInterval) -> TimeInterval {
        LyricLineOffsetResolution.quantize(committed + preview)
    }

    /// 循环试听区间（目标行在**生效后**的行数组里的下标）。
    ///
    /// start = max(0, line.start − 0.5)
    /// end   = 有下一行 ? min(next.start − 0.2, line.start + 6) : line.start + 5
    /// 兜底：end ≥ start + 1.0。目标行无时间戳 / 越界 → nil（不可试听）。
    static func auditionRange(lines: [LyricsLine], index: Int) -> LyricAuditionRange? {
        guard lines.indices.contains(index), let lineStart = lines[index].timestamp else { return nil }
        let start = max(0, lineStart - auditionLeadIn)
        let end = nextTimestamp(after: index, in: lines).map { nextStart in
            min(nextStart - auditionNextLineGap, lineStart + auditionMaximumSpan)
        } ?? (lineStart + auditionTailSpan)
        return LyricAuditionRange(start: start, end: max(end, start + auditionMinimumSpan))
    }

    /// 该不该回跳到起点（歌词轴时间 ≥ end − 0.05）。
    static func shouldLoop(time: TimeInterval, range: LyricAuditionRange) -> Bool {
        time >= range.end - loopTolerance
    }

    /// 整首分支的最终值（视图唯一入口）：量化 → 夹 ±5s（约定范围优先）→ 再按最早行夹负边界。
    ///
    /// ⚠️ `lineAdjustedLines` 必须是**只套逐行偏移**的行（`lineOffsetStore.adjustedLines(...)`）。
    /// 传已套整首偏移的行会把「已提交值」重复计入夹紧基线：例如行偏移后最早 2s、已提交 -1、
    /// 再拖 -1 时，正确结果 -2（2 + (-2) = 0），用错基线只会到 -1，显示值小于实际可调范围。
    ///
    /// 顺序不可换：先夹 ±`LyricSongOffsetResolution.maximumMagnitude`（整首偏移的约定范围，
    /// 与对齐 sheet 滑杆一致），再按「最早一行不早于 0」这条附加安全边界收窄 —— 后者只能更严，不能放宽。
    static func committedSongOffset(
        base: TimeInterval,
        delta: TimeInterval,
        lineAdjustedLines: [LyricsLine]
    ) -> TimeInterval {
        let magnitude = LyricSongOffsetResolution.maximumMagnitude
        let quantized = LyricSongOffsetResolution.quantize(base + delta)
        let capped = min(max(quantized, -magnitude), magnitude)
        return LyricSongOffsetResolution.clamped(capped, lines: lineAdjustedLines)
    }

    /// 预览行解算（视图唯一预览入口）。
    ///
    /// - Parameters:
    ///   - lineOffsets: 该曲已提交的逐行偏移（`LyricLineOffsetKey.storageKey → 秒`）。
    ///   - songOffset: 该曲已提交的整首偏移。
    ///   - previewDelta: 本次拖动增量（未提交）。
    /// - Returns: 套上已提交偏移 + 预览增量后的行数组（行序不变）。
    static func previewLines( // swiftlint:disable:this function_parameter_count
        lines: [LyricsLine],
        lineOffsets: [String: TimeInterval],
        songOffset: TimeInterval,
        scope: LyricAdjustScope,
        targetIndex: Int,
        previewDelta: TimeInterval
    ) -> [LyricsLine] {
        guard !lines.isEmpty else { return lines }
        guard lines.indices.contains(targetIndex) else { return lines }
        switch scope {
        case .line:
            let key = LyricLineOffsetResolution.keys(for: lines)[targetIndex].storageKey
            let base = lineOffsets[key] ?? 0
            let preview = LyricLineOffsetResolution.quantize(base + previewDelta)
            var offsets = lineOffsets
            if preview == 0 {
                offsets.removeValue(forKey: key)
            } else {
                offsets[key] = preview
            }
            let lineAdjusted = offsets.isEmpty
                ? lines
                : LyricLineOffsetResolution.adjustedLines(lines, offsets: offsets)
            return LyricSongOffsetResolution.adjustedLines(lineAdjusted, offset: songOffset)
        case .song:
            let lineAdjusted = lineOffsets.isEmpty
                ? lines
                : LyricLineOffsetResolution.adjustedLines(lines, offsets: lineOffsets)
            let shift = committedSongOffset(
                base: songOffset,
                delta: previewDelta,
                lineAdjustedLines: lineAdjusted
            )
            return LyricSongOffsetResolution.adjustedLines(lineAdjusted, offset: shift)
        }
    }

    /// 叠加两层偏移（消费点唯一取数口：先逐行、再整首）。
    static func adjustedLines(
        _ lines: [LyricsLine],
        lineOffsets: [String: TimeInterval],
        songOffset: TimeInterval
    ) -> [LyricsLine] {
        guard !lines.isEmpty else { return lines }
        let lineAdjusted = lineOffsets.isEmpty
            ? lines
            : LyricLineOffsetResolution.adjustedLines(lines, offsets: lineOffsets)
        return LyricSongOffsetResolution.adjustedLines(lineAdjusted, offset: songOffset)
    }

    /// 下一行的时间戳（跳过无时间戳行；无 → nil）。
    private static func nextTimestamp(after index: Int, in lines: [LyricsLine]) -> TimeInterval? {
        guard index + 1 < lines.count else { return nil }
        for next in (index + 1) ..< lines.count {
            if let ts = lines[next].timestamp { return ts }
        }
        return nil
    }
}
