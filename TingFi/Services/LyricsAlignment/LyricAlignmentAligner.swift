//
//  LyricAlignmentAligner.swift
//  TingFi
//
//  纯逻辑：把歌词行对齐到 ASR 时间轴（字符级单调 DP）。
//  禁止 import Speech / AVFoundation —— 本文件只吃 AsrToken，可离线单测。
//
//  算法见 docs/lyrics-alignment.md：
//    1. 歌词行 → 归一化字符序列（带行号），ASR token → 字符流（char 时间在 token 内线性摊派）
//    2. Needleman-Wunsch 全局对齐：匹配 +1 / 错配 −0.5 / gap −0.6（内部 ×10 存 Int32）
//       有原时间先验时只允许落在「期望时间 ±8s」的窄带内，防跨段错配
//    3. 每行统计命中字符 → similarity + start/end
//    4. 未命中行：常数偏移（MAD 小且样本够）或邻居插值
//       （多段演唱簇时按簇并集分配，跳过间奏静音；单簇 / 无词退回线性均分）
//    5. 单调化：严格不重叠、夹在 [0, duration]
//

import Foundation

struct LyricAlignmentAligner {
    /// 对齐输入行。
    struct LineInput: Equatable, Sendable {
        let text: String
        /// 原歌词时间（有 synced 歌词时的先验；plain 歌词为 nil）。
        let priorStart: TimeInterval?

        init(text: String, priorStart: TimeInterval? = nil) {
            self.text = text
            self.priorStart = priorStart
        }
    }

    /// 对齐输出（行时间 + 统计）。
    struct Result: Equatable, Sendable {
        let lines: [AlignedLyricLine]
        let matchedCount: Int
        /// 命中字符数（分母见 `characterCount`）。
        let matchedCharacters: Int
        /// 参与对齐的歌词有效字符总数。
        let characterCount: Int
        let medianOffset: TimeInterval
        let warnings: [String]
    }

    /// 低质告警的统计口径（避免把一堆裸参数传给 `warnings`）。
    private struct WarningStats {
        let lineCount: Int
        let matchedCount: Int
        let coverage: Double
    }

    // MARK: - 阈值（与 docs/lyrics-alignment.md 同步）

    /// 行相似度门槛：命中字符数 / 行字符数。
    static let matchThreshold = 0.6
    /// 低质判据（覆盖率下限）：识别覆盖率低于它即视为歌词可用内容太少。
    static let lowCoverage = 0.45
    /// 低质判据（锚点数下限）：命中行少于它即视为可用歌词太少。
    static let minAnchors = 3
    /// 允许参与锚点的最短行（1 字符行另判，见 matchLine）。
    static let minAnchorCharacters = 2
    /// 时间先验窄带半径（秒）：只允许落在期望时间 ±8s 内。
    static let priorBandSeconds: TimeInterval = 8
    /// 常数偏移可用的 MAD 上限（秒）：偏移不稳定说明不是整体平移。
    static let offsetLimitMAD: TimeInterval = 0.4
    /// 常数偏移的最少样本行数。
    static let minOffsetSamples = 3
    /// 内部估算用的最短时长（秒）：只用于插值/估算，不是最终输出下限。
    static let minLineDuration: TimeInterval = 0.2
    /// 最终输出的最小可读行时长（秒）：冲突时后续行整体后推。
    static let minDisplayDuration: TimeInterval = 0.8
    /// 无先验时估计每字时长的经验值（秒/字），用于估算行跨度。
    static let estimatedSecondsPerCharacter: TimeInterval = 0.22

    /// DP 打分（× 10 的整数，避免浮点比较误差）。
    private static let matchScore: Int32 = 10
    private static let mismatchScore: Int32 = -5
    private static let gapScore: Int32 = -6
    /// DP 规模上限（网格数 = 参考字符 × ASR 字符）：867s 实测样本 2283×4316≈9.85M（旧 8M 误杀）；24M×4B≈96MB，~2.4× 余量。
    static let maxGridCells = 24_000_000

    // MARK: - 主入口

    static func align(
        lines: [LineInput],
        tokens: [AsrToken],
        duration: TimeInterval,
        simplifyChinese: Bool,
        gridCellLimit: Int = maxGridCells // 测试 seam：注入小上限触发超限
    ) throws -> Result {
        let asr = asrCharacters(from: tokens)
        guard !asr.isEmpty else { throw LyricAlignmentError.alignmentFailed }

        // 1. 参考序列：所有行的归一化字符串起来（带行号）。
        var reference: [Character] = []
        var referenceLine: [Int] = []
        var lineCharacterCounts = [Int](repeating: 0, count: lines.count)
        for (index, line) in lines.enumerated() {
            let characters = LyricAlignmentTextNormalizer.normalizedCharacters(
                of: line.text,
                simplifyChinese: simplifyChinese
            )
            lineCharacterCounts[index] = characters.count
            reference.append(contentsOf: characters)
            referenceLine.append(contentsOf: repeatElement(index, count: characters.count))
        }
        guard !reference.isEmpty else { throw LyricAlignmentError.alignmentFailed }
        let gridCells = reference.count * asr.count
        guard gridCells <= gridCellLimit else {
            AppLog.warn(.general, "🎯 歌词对齐失败：DP 网格 ref=\(reference.count) × asr=\(asr.count) = \(gridCells) 超出上限 \(gridCellLimit)")
            throw LyricAlignmentError.alignmentTooLarge
        }

        // 2. 先验期望时间（每字符）：有原时间才能窄带。
        let expected = expectedTimes(
            lines: lines,
            lineCharacterCounts: lineCharacterCounts
        )

        // 3. 单调字符级 DP。
        let pairs = monotonicPairs(reference: reference, asr: asr, expected: expected)

        // 4. 每行命中统计。
        var matchedCharacters = [Int](repeating: 0, count: lines.count)
        var hitStarts = [TimeInterval?](repeating: nil, count: lines.count)
        var hitEnds = [TimeInterval?](repeating: nil, count: lines.count)
        for pair in pairs where reference[pair.reference] == asr[pair.asr].character {
            let line = referenceLine[pair.reference]
            matchedCharacters[line] += 1
            let start = asr[pair.asr].start
            let end = asr[pair.asr].end
            hitStarts[line] = min(hitStarts[line] ?? start, start)
            hitEnds[line] = max(hitEnds[line] ?? end, end)
        }

        var similarities = [Double](repeating: 0, count: lines.count)
        var isMatched = [Bool](repeating: false, count: lines.count)
        for index in lines.indices {
            guard lineCharacterCounts[index] > 0 else { continue }
            let similarity = Double(matchedCharacters[index]) / Double(lineCharacterCounts[index])
            similarities[index] = similarity
            if lineCharacterCounts[index] >= minAnchorCharacters {
                isMatched[index] = similarity >= matchThreshold
            } else {
                // 单字符行：只有那一个字精确命中才算（否则任何一行都「100% 命中」）。
                isMatched[index] = matchedCharacters[index] == 1
            }
        }
        let matchedCount = isMatched.reduce(into: 0) { count, value in if value { count += 1 } }
        guard matchedCount > 0 else { throw LyricAlignmentError.alignmentFailed }

        // 5. 常数偏移（有先验的命中行才参与）。
        var offsets: [TimeInterval] = []
        for index in lines.indices where isMatched[index] {
            guard let prior = lines[index].priorStart, let start = hitStarts[index] else { continue }
            offsets.append(start - prior)
        }
        let medianOffset = median(offsets) ?? 0
        let mad = median(offsets.map { abs($0 - medianOffset) }) ?? 0
        let usesConstantOffset = offsets.count >= minOffsetSamples && mad < offsetLimitMAD

        // 6. 逐行初值：命中行用 ASR 时间；未命中行能偏移就先偏移，否则留空等插值。
        var starts = [TimeInterval?](repeating: nil, count: lines.count)
        var ends = [TimeInterval?](repeating: nil, count: lines.count)
        var isInterpolated = [Bool](repeating: true, count: lines.count)
        for index in lines.indices {
            if isMatched[index], let start = hitStarts[index] {
                starts[index] = start
                ends[index] = max(hitEnds[index] ?? start, start + minLineDuration)
                isInterpolated[index] = false
            } else if usesConstantOffset, let prior = lines[index].priorStart {
                let start = max(0, prior + medianOffset)
                starts[index] = start
                ends[index] = start + estimatedDuration(characterCount: lineCharacterCounts[index])
            }
        }

        // 7. 空档插值：优先落在缺口内的「演唱簇」并集上（跳过间奏静音），
        //    单簇 / 无词 / 覆盖不足时退回按字符数线性分摊前后锚点之间的时间。
        interpolateGaps(
            starts: &starts,
            ends: &ends,
            lineCharacterCounts: lineCharacterCounts,
            duration: duration,
            tokens: tokens
        )

        // 8. 单调化 + 夹在 [0, duration]。
        let limit = effectiveLimit(starts: starts, ends: ends, duration: duration)
        var aligned: [AlignedLyricLine] = []
        aligned.reserveCapacity(lines.count)
        var previousEnd: TimeInterval = 0
        for index in lines.indices {
            var start = max(starts[index] ?? previousEnd, previousEnd)
            if start > limit { start = limit }
            var end = ends[index] ?? (start + minDisplayDuration)
            // 可读时长下限：冲突时后续行后推，而不是把行压成 0.2s（limit 边界除外）。
            let minimumEnd = min(start + minDisplayDuration, limit)
            if end < minimumEnd { end = minimumEnd }
            end = min(max(end, start), limit)
            aligned.append(
                AlignedLyricLine(
                    index: index,
                    start: start,
                    end: end,
                    similarity: similarities[index],
                    isInterpolated: isInterpolated[index]
                )
            )
            previousEnd = end
        }

        // 9. 逐字时间：只消费已算好的行级结果与 exact match 配对，不参与行级任何计算。
        let lineOffsets = lineStartOffsets(lineCharacterCounts)
        var hitsByLine = [[LyricCharHit]](repeating: [], count: lines.count)
        for pair in pairs where reference[pair.reference] == asr[pair.asr].character {
            let line = referenceLine[pair.reference]
            hitsByLine[line].append(
                LyricCharHit(
                    offset: pair.reference - lineOffsets[line],
                    start: asr[pair.asr].start,
                    end: asr[pair.asr].end
                )
            )
        }
        for index in aligned.indices {
            aligned[index].charTimings = LyricCharTimingBuilder.timings(
                characterCount: lineCharacterCounts[index],
                lineStart: aligned[index].start,
                lineEnd: aligned[index].end,
                hits: hitsByLine[index]
            )
        }

        let matchedCharacterTotal = matchedCharacters.reduce(0, +)
        let characterTotal = lineCharacterCounts.reduce(0, +)
        let warningStats = WarningStats(
            lineCount: lines.count,
            matchedCount: matchedCount,
            coverage: characterTotal > 0 ? Double(matchedCharacterTotal) / Double(characterTotal) : 0
        )
        return Result(
            lines: aligned,
            matchedCount: matchedCount,
            matchedCharacters: matchedCharacterTotal,
            characterCount: characterTotal,
            medianOffset: medianOffset,
            warnings: warnings(
                stats: warningStats,
                offsets: offsets,
                usesConstantOffset: usesConstantOffset,
                mad: mad
            )
        )
    }

    // MARK: - ASR 字符流

    private struct AsrCharacter {
        let character: Character
        let start: TimeInterval
        let end: TimeInterval
    }

    /// token → 字符流。
    ///
    /// 粒度按脚本分流：
    /// - **音节文字**（Han / Hiragana / Katakana / Hangul）：字符时间在 token 内部线性摊派，
    ///   即「按字」推进（中文 / 日文 / 韩文一字一亮）；
    /// - **其他文字**（拉丁、西里尔、希腊等）：同一 token 的所有字母共用 `token.start`，
    ///   end 取 `token.end` —— 即「按词」推进：整词同刻到达，不做词内摊派。
    ///   英文按字母跳会碎成一串半音节，观感上完全对不上人声。
    private static func asrCharacters(from tokens: [AsrToken]) -> [AsrCharacter] {
        var characters: [AsrCharacter] = []
        for token in tokens {
            let normalized = LyricAlignmentTextNormalizer.normalizedCharacters(
                of: token.text,
                simplifyChinese: false
            )
            guard !normalized.isEmpty else { continue }
            let tokenEnd = max(token.end, token.start)
            if normalized.contains(where: isSyllabicScript) {
                let span = tokenEnd - token.start
                let step = span / Double(normalized.count)
                for (offset, character) in normalized.enumerated() {
                    let start = token.start + step * Double(offset)
                    let end = token.start + step * Double(offset + 1)
                    characters.append(
                        AsrCharacter(character: character, start: start, end: max(end, start))
                    )
                }
            } else {
                // 按词：整词共用一个时间窗，词内字母 start / end 完全相同。
                for character in normalized {
                    characters.append(
                        AsrCharacter(character: character, start: token.start, end: tokenEnd)
                    )
                }
            }
        }
        return characters
    }

    /// 该字符是否属于「按字推进」的音节文字（Han / Hiragana / Katakana / Hangul）。
    ///
    /// 不用「是否非 ASCII」判据：西里尔 / 希腊是拉丁式字母（按字跳只剩半音节），泰文 / 阿拉伯文
    /// 是连写文字（词内没有「一字一亮」）；只有一音节一字的文字才逐字点亮。也用不了 script
    /// 属性：Swift 的 `Unicode.Scalar.Properties` 不暴露它（无 `Unicode.Script`，实测编不过）。
    /// 故用 `isIdeographic`（Han 派生属性，含 〇 等，自动覆盖 CJK 扩展区）+ 音节文字 block 区间。
    static func isSyllabicScript(_ character: Character) -> Bool {
        character.unicodeScalars.contains(where: { scalar in
            if scalar.properties.isIdeographic { return true }
            switch scalar.value {
            case 0x3040 ... 0x309F, // Hiragana
                 0x30A0 ... 0x30FF, // Katakana
                 0x31F0 ... 0x31FF, // Katakana Phonetic Extensions
                 0xFF66 ... 0xFF9F, // Halfwidth Katakana（含浊点）
                 0x1B000 ... 0x1B16F, // Kana Supplement / Extended-A
                 0x1100 ... 0x11FF, // Hangul Jamo
                 0x3130 ... 0x318F, // Hangul Compatibility Jamo
                 0xA960 ... 0xA97F, // Hangul Jamo Extended-A
                 0xAC00 ... 0xD7AF, // Hangul Syllables
                 0xD7B0 ... 0xD7FF, // Hangul Jamo Extended-B
                 0xFFA0 ... 0xFFDC: // Halfwidth Hangul
                return true
            default:
                return false
            }
        })
    }

    // MARK: - 先验窄带

    /// 每个参考字符的期望时间（nil = 该行无先验，不限窄带）。
    private static func expectedTimes(
        lines: [LineInput],
        lineCharacterCounts: [Int]
    ) -> [TimeInterval?] {
        var expected: [TimeInterval?] = []
        for (index, line) in lines.enumerated() {
            let count = lineCharacterCounts[index]
            guard count > 0 else { continue }
            guard let prior = line.priorStart else {
                expected.append(contentsOf: repeatElement(nil, count: count))
                continue
            }
            let span = estimatedSpan(lineIndex: index, lines: lines, characterCount: count)
            for offset in 0 ..< count {
                expected.append(prior + Double(offset) / Double(count) * span)
            }
        }
        return expected
    }

    /// 一行的时间跨度估计：下一行先验 − 本行先验；没有下一行就按字数估。
    private static func estimatedSpan(
        lineIndex: Int,
        lines: [LineInput],
        characterCount: Int
    ) -> TimeInterval {
        let prior = lines[lineIndex].priorStart ?? 0
        for next in lines.index(after: lineIndex) ..< lines.count {
            guard let nextPrior = lines[next].priorStart else { continue }
            if nextPrior > prior {
                return min(max(nextPrior - prior, 0.5), 30)
            }
        }
        return min(
            max(Double(characterCount) * estimatedSecondsPerCharacter, 1),
            15
        )
    }

    private static func allowsAlignment(expected: [TimeInterval?], reference: Int, asrTime: TimeInterval) -> Bool {
        guard let expectedTime = expected[reference] else { return true }
        return abs(asrTime - expectedTime) <= priorBandSeconds
    }

    // MARK: - DP

    private struct Pair {
        let reference: Int
        let asr: Int
    }

    /// Needleman-Wunsch 全局对齐，返回单调递增的配对序列。
    private static func monotonicPairs(
        reference: [Character],
        asr: [AsrCharacter],
        expected: [TimeInterval?]
    ) -> [Pair] {
        let referenceCount = reference.count
        let asrCount = asr.count
        let width = asrCount + 1
        var scores = [Int32](repeating: 0, count: (referenceCount + 1) * width)

        for row in 1 ... referenceCount {
            scores[row * width] = Int32(row) * gapScore
        }
        for column in 1 ... asrCount {
            scores[column] = Int32(column) * gapScore
        }

        for row in 1 ... referenceCount {
            let rowBase = row * width
            let previousBase = rowBase - width
            let character = reference[row - 1]
            for column in 1 ... asrCount {
                let gapInReference = scores[previousBase + column] + gapScore
                let gapInASR = scores[rowBase + column - 1] + gapScore
                var best = max(gapInReference, gapInASR)
                if allowsAlignment(
                    expected: expected,
                    reference: row - 1,
                    asrTime: asr[column - 1].start
                ) {
                    let pairScore = character == asr[column - 1].character ? matchScore : mismatchScore
                    best = max(best, scores[previousBase + column - 1] + pairScore)
                }
                scores[rowBase + column] = best
            }
        }

        var pairs: [Pair] = []
        pairs.reserveCapacity(min(referenceCount, asrCount))
        var row = referenceCount
        var column = asrCount
        while row > 0 && column > 0 {
            let current = scores[row * width + column]
            let diagonalBase = (row - 1) * width + (column - 1)
            if allowsAlignment(
                expected: expected,
                reference: row - 1,
                asrTime: asr[column - 1].start
            ) {
                let pairScore = reference[row - 1] == asr[column - 1].character
                    ? matchScore
                    : mismatchScore
                if current == scores[diagonalBase] + pairScore {
                    pairs.append(Pair(reference: row - 1, asr: column - 1))
                    row -= 1
                    column -= 1
                    continue
                }
            }
            if current == scores[(row - 1) * width + column] + gapScore {
                row -= 1
                continue
            }
            if current == scores[row * width + column - 1] + gapScore {
                column -= 1
                continue
            }
            // 理论上不可达；保守地退一格，避免死循环。
            row -= 1
            column -= 1
        }
        return pairs.reversed()
    }

    // MARK: - 插值与兜底

    private static func estimatedDuration(characterCount: Int) -> TimeInterval {
        max(minLineDuration, Double(max(characterCount, 1)) * estimatedSecondsPerCharacter)
    }

    /// 给所有还没有时间的行按字符权重插值（前后锚点之间）。
    ///
    /// 间奏感知：缺口内可能同时有「长静音 + 一段短演唱」。若 token 能切出 ≥2 段演唱簇，
    /// 就把未命中行按字符权重投到**簇并集**上（压缩时间轴，自然跳过静音），
    /// 每行 start 都落在某段演唱里；单簇 / 无词 / 簇总时长不够时退回线性均分。
    private static func interpolateGaps(
        starts: inout [TimeInterval?],
        ends: inout [TimeInterval?],
        lineCharacterCounts: [Int],
        duration: TimeInterval,
        tokens: [AsrToken]
    ) {
        var index = 0
        while index < starts.count {
            guard starts[index] == nil else {
                index += 1
                continue
            }
            var last = index
            while last + 1 < starts.count, starts[last + 1] == nil {
                last += 1
            }
            let lowerBound = index > 0 ? (ends[index - 1] ?? 0) : 0
            let upperBound: TimeInterval
            if last + 1 < starts.count, let nextStart = starts[last + 1] {
                upperBound = max(nextStart, lowerBound + minLineDuration)
            } else {
                upperBound = max(duration, lowerBound + minLineDuration)
            }
            let bounds = LyricInterludePlanner.GapBounds(lower: lowerBound, upper: upperBound)
            let weights = (index ... last).map { max(lineCharacterCounts[$0], 1) }
            let clusters = LyricInterludePlanner.clusters(tokens: tokens, bounds: bounds)
            let clusterSpan = LyricInterludePlanner.totalDuration(clusters)
            if clusters.count >= 2, clusterSpan >= minLineDuration * Double((index ... last).count) {
                LyricInterludePlanner.distribute(
                    starts: &starts,
                    ends: &ends,
                    range: index ... last,
                    weights: weights,
                    clusters: clusters
                )
            } else {
                distributeLinesEvenly(
                    starts: &starts,
                    ends: &ends,
                    range: index ... last,
                    weights: weights,
                    bounds: bounds
                )
            }
            index = last + 1
        }
    }

    /// 旧口径：按字符权重线性分摊 lowerBound…upperBound（无词 / 单簇 / 覆盖不足时）。
    private static func distributeLinesEvenly(
        starts: inout [TimeInterval?],
        ends: inout [TimeInterval?],
        range: ClosedRange<Int>,
        weights: [Int],
        bounds: LyricInterludePlanner.GapBounds
    ) {
        let totalWeight = weights.reduce(0, +)
        let span = max(bounds.upper - bounds.lower, minLineDuration * Double(range.count))
        var cursor = bounds.lower
        for (offset, lineIndex) in range.enumerated() {
            let share = span * Double(weights[offset]) / Double(totalWeight)
            starts[lineIndex] = cursor
            ends[lineIndex] = cursor + max(share, 0.05)
            cursor = ends[lineIndex] ?? cursor
        }
    }

    // MARK: - 逐字时间

    /// 每行有效字符在全局 reference 序列里的起始下标。
    private static func lineStartOffsets(_ counts: [Int]) -> [Int] {
        var offsets = [Int](repeating: 0, count: counts.count)
        var running = 0
        for (index, count) in counts.enumerated() {
            offsets[index] = running
            running += count
        }
        return offsets
    }

    private static func effectiveLimit(
        starts: [TimeInterval?],
        ends: [TimeInterval?],
        duration: TimeInterval
    ) -> TimeInterval {
        if duration > 0 { return duration }
        let lastEnd = ends.compactMap { $0 }.max() ?? 0
        let lastStart = starts.compactMap { $0 }.max() ?? 0
        return max(max(lastEnd, lastStart), 1)
    }

    private static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    private static func warnings(
        stats: WarningStats,
        offsets: [TimeInterval],
        usesConstantOffset: Bool,
        mad: TimeInterval
    ) -> [String] {
        var warnings: [String] = []
        if stats.matchedCount < minAnchors || stats.coverage < lowCoverage {
            let percent = Int((stats.coverage * 100).rounded())
            warnings.append(
                "低质判据触发（识别覆盖率 " + String(percent) + "%，命中 "
                    + String(stats.matchedCount) + "/" + String(stats.lineCount) + " 行）：歌词可能与音频不对应"
            )
        }
        if !offsets.isEmpty, !usesConstantOffset {
            warnings.append(
                "原时间偏移不稳定（样本 " + String(offsets.count)
                    + " 行，MAD " + formatted(mad) + "s）：未使用常数偏移，改用邻位插值"
            )
        }
        return warnings
    }

    private static func formatted(_ value: TimeInterval) -> String {
        String(format: "%.2f", value)
    }
}
