//
//  LyricCharTimingBuilder.swift
//  TingFi
//
//  逐字时间的纯函数：把 exact match 命中的 ASR 字符时间铺满一行有效字符。
//  只吃值、不碰 ASR / 对齐器状态；从 LyricAlignmentAligner 拆出（结构预算 600 行）。
//
//  与 row 级结果零耦合：调用方传入已定稿的 [lineStart, lineEnd]，本文件只负责行内分配。
//

import Foundation

/// 一个 exact match 命中的字（offset = 行内有效字符序号，0 起）。
struct LyricCharHit: Equatable, Sendable {
    let offset: Int
    let start: TimeInterval
    let end: TimeInterval
}

enum LyricCharTimingBuilder {
    /// 单字最短时长（秒）：逐字时间必须 `end > start`。
    static let minCharDuration: TimeInterval = 0.01

    /// 一行内每个有效字符的时间。
    ///
    /// 规则：
    /// 1. exact match 的字符直接取该 ASR 字符的 [start,end]；
    /// 2. 行内未命中的字符在左右最近命中之间线性插值，行首/行尾缺口向行边界收敛；
    /// 3. 整行无命中（isInterpolated）时在最终 [start,end] 内按字符数等分；
    /// 4. 结果全部落在行内、start 单调不减、end > start（≥ 0.01s）；
    /// 5. count == 有效字符数；无有效字符、或行时长 < 0.01s（结尾被截成 0 时长）给 nil。
    static func timings(
        characterCount: Int,
        lineStart: TimeInterval,
        lineEnd: TimeInterval,
        hits: [LyricCharHit]
    ) -> [LyricCharTiming]? {
        guard characterCount > 0 else { return nil }
        let span = lineEnd - lineStart
        guard span >= minCharDuration else { return nil }

        var starts = [TimeInterval?](repeating: nil, count: characterCount)
        var ends = [TimeInterval?](repeating: nil, count: characterCount)
        for hit in hits where starts.indices.contains(hit.offset) {
            starts[hit.offset] = min(starts[hit.offset] ?? hit.start, hit.start)
            ends[hit.offset] = max(ends[hit.offset] ?? hit.end, hit.end)
        }

        let hitOffsets = starts.indices.filter { starts[$0] != nil }
        if hitOffsets.isEmpty {
            let step = span / Double(characterCount)
            for offset in 0 ..< characterCount {
                starts[offset] = lineStart + step * Double(offset)
                ends[offset] = lineStart + step * Double(offset + 1)
            }
        } else {
            // 行首缺口：行 start → 首个命中 start。
            let first = hitOffsets[0]
            if first > 0 {
                let upper = max(starts[first] ?? lineStart, lineStart)
                let step = (upper - lineStart) / Double(first)
                for offset in 0 ..< first {
                    starts[offset] = lineStart + step * Double(offset)
                    ends[offset] = lineStart + step * Double(offset + 1)
                }
            }
            // 命中之间：上一命中 end → 下一命中 start，线性插值。
            for index in 0 ..< (hitOffsets.count - 1) {
                let left = hitOffsets[index]
                let right = hitOffsets[index + 1]
                let gap = right - left - 1
                guard gap > 0 else { continue }
                let lower = clamped(ends[left] ?? lineStart, lineStart, lineEnd)
                let upper = max(clamped(starts[right] ?? lineEnd, lineStart, lineEnd), lower)
                let step = (upper - lower) / Double(gap + 1)
                for offset in 1 ... gap {
                    starts[left + offset] = lower + step * Double(offset)
                    ends[left + offset] = lower + step * Double(offset + 1)
                }
            }
            // 行尾缺口：最后命中 end → 行 end。
            let last = hitOffsets[hitOffsets.count - 1]
            if last < characterCount - 1 {
                let lower = clamped(ends[last] ?? lineStart, lineStart, lineEnd)
                let gap = characterCount - 1 - last
                let step = (lineEnd - lower) / Double(gap + 1)
                for offset in 1 ... gap {
                    starts[last + offset] = lower + step * Double(offset)
                    ends[last + offset] = lower + step * Double(offset + 1)
                }
            }
        }

        // 收口：夹在行内、start 单调不减、end > start。
        let latestStart = lineEnd - minCharDuration
        var timings: [LyricCharTiming] = []
        timings.reserveCapacity(characterCount)
        var previousStart = lineStart
        var previousEnd = lineStart
        for offset in 0 ..< characterCount {
            let desiredStart = starts[offset] ?? lineStart
            let start = min(max(desiredStart, previousStart, previousEnd), latestStart)
            let desiredEnd = ends[offset] ?? (start + minCharDuration)
            let end = min(max(desiredEnd, start + minCharDuration), lineEnd)
            timings.append(LyricCharTiming(start: start, end: end))
            previousStart = start
            previousEnd = end
        }
        return timings
    }

    private static func clamped(_ value: TimeInterval, _ lower: TimeInterval, _ upper: TimeInterval) -> TimeInterval {
        min(max(value, lower), upper)
    }
}
