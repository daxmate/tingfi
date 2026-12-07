//
//  LyricGenerationSplitter.swift
//  TingFi
//
//  自制歌词（无参考文本）的切行纯逻辑：ASR token → 歌词行。
//  只吃 AsrToken / Foundation，不依赖 Speech / AVFoundation，可在任意平台单测。
//
//  切行判据（全部可配）：
//   1) 相邻 token 静默 ≥ lineGap 断行；
//   2) 当前行时长 ≥ maxLineDuration 断行；
//   3) 当前行有效字符数达到上限断行（CJK 主导 20 字 / 拉丁主导 40 字符）；
//   4) token 含行尾标点（。！？．.!?，,；;）时在该 token 后断行；
//   5) 过短行（有效字符 < 2）向后合并，避免一行一个字；
//   6) 输出按 start 升序、不重叠，行间尽量保留 minimumLineGap 的间隔。
//

import Foundation

/// 生成歌词的一行：文本 + 起止时间（秒）。
struct GeneratedLyricLine: Equatable, Sendable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
}

/// 无参考文本歌词的切行器（纯函数，无状态）。
enum LyricGenerationSplitter {
    /// 切行参数。全部有默认值，调用方只覆盖关心的项。
    struct Options: Equatable, Sendable {
        /// 相邻 token 静默达到该值即断行（秒）。
        var lineGap: TimeInterval = 0.6
        /// 单行最长时长（秒）。
        var maxLineDuration: TimeInterval = 8
        /// CJK 主导行的字符上限（字）。
        var cjkMaxCharacters = 20
        /// 拉丁主导行的字符上限（字符）。
        var latinMaxCharacters = 40
        /// 短行阈值：有效字符少于此值的行向后合并。
        var minimumLineCharacters = 2
        /// 相邻行之间的目标间隔（秒）：end 不晚于下一行 start − 该值。
        var minimumLineGap: TimeInterval = 0.2

        static let `default` = Options()
    }

    // MARK: - 入口

    /// ASR token → 歌词行。输入不要求有序；空文本 token 被忽略。
    static func split(tokens: [AsrToken], options: Options = .default) -> [GeneratedLyricLine] {
        let sortedTokens = tokens.enumerated()
            .sorted { lhs, rhs in
                lhs.element.start == rhs.element.start
                    ? lhs.offset < rhs.offset
                    : lhs.element.start < rhs.element.start
            }
            .map(\.element)

        var raw: [GeneratedLyricLine] = []
        var text = ""
        var start: TimeInterval = 0
        var end: TimeInterval = 0
        var hasContent = false

        func flush() {
            guard hasContent else { return }
            raw.append(GeneratedLyricLine(text: text, start: start, end: max(end, start)))
            text = ""
            start = 0
            end = 0
            hasContent = false
        }

        for token in sortedTokens {
            let tokenText = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tokenText.isEmpty else { continue }

            if hasContent {
                let gap = token.start - end
                let duration = end - start
                let characters = effectiveCharacterCount(in: text)
                if gap >= options.lineGap
                    || duration >= options.maxLineDuration
                    || characters >= maxCharacters(for: text, options: options) {
                    flush()
                }
            }

            if hasContent {
                text = joined(text, tokenText)
                end = max(end, token.end)
            } else {
                text = tokenText
                start = token.start
                end = token.end
                hasContent = true
            }

            if tokenText.contains(where: { lineEndingPunctuation.contains($0) }) {
                flush()
            }
        }
        flush()

        let merged = mergeShortLines(raw, minimumCharacters: options.minimumLineCharacters)
        return normalized(merged, minimumGap: options.minimumLineGap)
    }

    /// 行文本以换行拼接（用于 plainLyrics 草稿）。
    static func plainText(from lines: [GeneratedLyricLine]) -> String {
        lines.map(\.text).joined(separator: "\n")
    }

    /// LRC 文本：[mm:ss.xx] 行文本，毫秒取两位（百分秒），按行序输出。
    static func lrc(from lines: [GeneratedLyricLine]) -> String {
        lines.map { line in
            let totalCentiseconds = Int((max(0, line.start) * 100).rounded())
            let minutes = totalCentiseconds / 6000
            let seconds = (totalCentiseconds % 6000) / 100
            let centiseconds = totalCentiseconds % 100
            let stamp = String(format: "[%02d:%02d.%02d]", minutes, seconds, centiseconds)
            return stamp + " " + line.text
        }
        .joined(separator: "\n")
    }

    /// 有效字符数：字母 / 数字 / CJK 才算，空白与标点不计（短行判定与质量启发式共用）。
    static func effectiveCharacterCount(in text: String) -> Int {
        text.unicodeScalars.reduce(into: 0) { count, scalar in
            if isCJK(scalar) || scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar) {
                count += 1
            }
        }
    }

    // MARK: - 断行辅助

    /// 行尾标点：命中即在该 token 后断行。
    private static let lineEndingPunctuation: Set<Character> = [
        "。", "！", "？", "．", ".", "!", "?", "，", ",", "；", ";",
    ]

    /// 当前行的字符上限：按行内书写系统判断（CJK ≥ 拉丁即视为 CJK 主导）。
    private static func maxCharacters(for text: String, options: Options) -> Int {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                cjk += 1
            } else if isLatin(scalar) {
                latin += 1
            }
        }
        return cjk > 0 && cjk >= latin ? options.cjkMaxCharacters : options.latinMaxCharacters
    }

    /// 拼接 token 文本：中文/日文/韩文与标点直接相连，拉丁词之间补一个空格。
    private static func joined(_ lhs: String, _ rhs: String) -> String {
        guard !lhs.isEmpty else { return rhs }
        guard !rhs.isEmpty else { return lhs }
        if let first = rhs.first, lineEndingPunctuation.contains(first) {
            return lhs + rhs
        }
        if let last = lhs.last, isTightJoining(last) {
            return lhs + rhs
        }
        if let first = rhs.first, isTightJoining(first) {
            return lhs + rhs
        }
        return lhs + " " + rhs
    }

    /// 过短行向后合并：优先并入下一行（起点前移），末行则并入上一行。
    private static func mergeShortLines(
        _ lines: [GeneratedLyricLine],
        minimumCharacters: Int
    ) -> [GeneratedLyricLine] {
        var pending = lines
        var result: [GeneratedLyricLine] = []
        var index = 0

        while index < pending.count {
            let line = pending[index]
            if effectiveCharacterCount(in: line.text) < minimumCharacters {
                if index + 1 < pending.count {
                    let next = pending[index + 1]
                    pending[index + 1] = GeneratedLyricLine(
                        text: joined(line.text, next.text),
                        start: line.start,
                        end: max(line.end, next.end)
                    )
                    index += 1
                    continue
                }
                if !result.isEmpty {
                    let previous = result.removeLast()
                    result.append(
                        GeneratedLyricLine(
                            text: joined(previous.text, line.text),
                            start: previous.start,
                            end: max(previous.end, line.end)
                        )
                    )
                    index += 1
                    continue
                }
            }
            result.append(line)
            index += 1
        }
        return result
    }

    /// 排序 + 单调不重叠：end 不晚于下一行 start（尽量提前 minimumGap），且 end ≥ start。
    private static func normalized(
        _ lines: [GeneratedLyricLine],
        minimumGap: TimeInterval
    ) -> [GeneratedLyricLine] {
        let ordered = lines.enumerated()
            .sorted { lhs, rhs in
                lhs.element.start == rhs.element.start
                    ? lhs.offset < rhs.offset
                    : lhs.element.start < rhs.element.start
            }
            .map(\.element)

        var result = ordered
        for index in result.indices {
            let line = result[index]
            var lineEnd = line.end
            if index + 1 < result.count {
                let nextStart = result[index + 1].start
                let limit = nextStart - minimumGap
                lineEnd = limit > line.start
                    ? min(lineEnd, limit)
                    : min(lineEnd, nextStart)
            }
            result[index] = GeneratedLyricLine(
                text: line.text,
                start: line.start,
                end: max(line.start, lineEnd)
            )
        }
        return result
    }

    // MARK: - 字符脚本

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040 ... 0x30FF, 0x31F0 ... 0x31FF,
             0x1100 ... 0x11FF, 0x3130 ... 0x318F, 0xAC00 ... 0xD7AF,
             0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF:
            return true
        default:
            return false
        }
    }

    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0041 ... 0x005A, 0x0061 ... 0x007A, 0x00C0 ... 0x024F:
            return true
        default:
            return false
        }
    }

    /// CJK 字符与字符直接相连，不加空格。
    private static func isTightJoining(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return isCJK(scalar)
    }
}
