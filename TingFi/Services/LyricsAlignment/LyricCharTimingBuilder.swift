//
//  LyricCharTimingBuilder.swift
//  TingFi
//
//  逐字时间的纯函数：把 exact match 命中的 ASR 字符时间铺满一行有效字符。
//  只吃值、不碰 ASR / 对齐器状态；从 LyricAlignmentAligner 拆出（结构预算 600 行）。
//
//  与 row 级结果零耦合：调用方传入已定稿的 [lineStart, lineEnd]，本文件只负责行内分配。
//
//  粒度：中文 / 日文 / 韩文按字推进；拉丁等拼音文字按词推进 —— 同一个单词的所有字母
//  start / end 完全相同（整词同刻点亮），因此**允许字符之间时间窗重叠**。
//  `end` 的唯一用途是给「未命中字符」算插值缺口（上一个命中 end → 下一个命中 start），
//  重叠不影响该计算；渲染只读 `start`（`LyricKaraokeProgress.filledCount`），从不读 end。
//  所以收口只要求 start 单调不减、end >= start + 0.01，不要求严格不重叠。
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
    ///    同一单词的字母共用同一 [start,end] 是正常输出，不强行摊开；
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
        // 只压 start（不参考上一字符的 end）—— 按词推进时同词字母共用同一时间窗，
        // 用 previousEnd 收口会把它们按 0.01s/字母摊开，正好抵消「整词同时点亮」。
        let latestStart = max(lineEnd - minCharDuration, lineStart)
        var timings: [LyricCharTiming] = []
        timings.reserveCapacity(characterCount)
        var previousStart = lineStart
        for offset in 0 ..< characterCount {
            let desiredStart = starts[offset] ?? previousStart
            let start = min(max(desiredStart, previousStart), latestStart)
            let desiredEnd = ends[offset] ?? (start + minCharDuration)
            let end = min(max(desiredEnd, start + minCharDuration), lineEnd)
            timings.append(LyricCharTiming(start: start, end: end))
            previousStart = start
        }
        return timings
    }

    private static func clamped(_ value: TimeInterval, _ lower: TimeInterval, _ upper: TimeInterval) -> TimeInterval {
        min(max(value, lower), upper)
    }
}
