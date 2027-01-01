//
//  LyricAlignmentAlignerTests.swift
//  TingFiTests
//
//  纯逻辑对齐器：完美匹配 / 常数偏移 / 漏句插值 / 重复副歌 / 单调与边界 / 全不匹配。
//

import Foundation
import Testing

@testable import TingFi
struct LyricAlignmentAlignerTests {
    private func line(_ text: String, _ prior: TimeInterval?) -> LyricAlignmentAligner.LineInput {
        LyricAlignmentAligner.LineInput(text: text, priorStart: prior)
    }

    private func token(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> AsrToken {
        AsrToken(text: text, start: start, end: end)
    }

    @Test("完美匹配：行时间贴 ASR，全部非插值")
    func perfectMatch() throws {
        let lines = [line("第一句歌词", 0), line("第二句歌词", 2)]
        let tokens = [token("第一句歌词", 0.2, 1.8), token("第二句歌词", 2.2, 3.8)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 2)
        #expect(abs(result.lines[0].start - 0.2) < 0.02)
        #expect(abs(result.lines[1].start - 2.2) < 0.02)
        #expect(abs(result.lines[0].similarity - 1) < 0.001)
        #expect(result.lines.allSatisfy { !$0.isInterpolated })
    }

    @Test("整体常数偏移：原时间比音频晚 3.7s → offset ≈ −3.7，输出贴 ASR")
    func constantOffset() throws {
        let lines = [line("第一句歌词", 3.7), line("第二句歌词", 5.7)]
        let tokens = [token("第一句歌词", 0, 2), token("第二句歌词", 2, 4)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(abs(result.medianOffset + 3.7) < 0.05)
        #expect(abs(result.lines[0].start - 0) < 0.02)
        #expect(abs(result.lines[1].start - 2) < 0.02)
        #expect(result.matchedCount == 2)
    }

    @Test("ASR 漏一整句：该行插值且夹在邻居之间")
    func missingLineInterpolates() throws {
        // 三行用完全不同字面，避免「半句相同」被 DP 判成部分命中。
        let lines = [line("春风吹过山岗", 0), line("夏雨落在窗前", 2), line("秋叶飘零无声", 4)]
        let tokens = [token("春风吹过山岗", 0, 2), token("秋叶飘零无声", 4, 6)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 2)
        let middle = result.lines[1]
        #expect(middle.isInterpolated)
        #expect(middle.start >= result.lines[0].end - 0.001)
        #expect(middle.end <= result.lines[2].start + 0.001)
        #expect(result.lines[2].start >= result.lines[0].end)
    }

    @Test("重复副歌（同文本 3 次）按位置单调分配，不塌到第一处")
    func repeatedChorus() throws {
        let chorus = "副歌部分"
        let verse = "尾声段落"
        var lines: [LyricAlignmentAligner.LineInput] = []
        var tokens: [AsrToken] = []
        for round in 0 ..< 3 {
            let base = Double(round) * 10
            lines.append(line(chorus, base))
            lines.append(line(verse, base + 2))
            tokens.append(token(chorus, base, base + 1.8))
            tokens.append(token(verse, base + 2, base + 3.8))
        }

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 30,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 6)
        let starts = result.lines.map(\.start)
        for index in 1 ..< starts.count {
            #expect(starts[index] > starts[index - 1])
        }
        #expect(abs(starts[4] - 20) < 0.02)
    }

    @Test("输出严格单调不重叠，且全部落在 [0, duration]")
    func monotonicWithinDuration() throws {
        let lines = [
            line("第一句歌词", 0),
            line("第二句歌词", 2),
            line("第三句歌词", 4),
            line("第四句歌词", 6),
        ]
        // 一个超长 token 把前两行挤到一起，逼出插值与单调化。
        let tokens = [token("第一句歌词", 0.1, 3.9), token("第四句歌词", 4.1, 6.5)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 9,
            simplifyChinese: false
        )

        for (index, aligned) in result.lines.enumerated() {
            #expect(aligned.start >= 0)
            #expect(aligned.end <= 9 + 0.001)
            #expect(aligned.end >= aligned.start)
            if index > 0 {
                #expect(aligned.start >= result.lines[index - 1].end - 0.001)
            }
        }
    }

    @Test("完全无匹配：抛 alignmentFailed")
    func noMatchThrows() {
        let lines = [line("完全不同的词句", 0)]
        let tokens = [token("zzz qqq", 0, 2)]

        #expect(throws: LyricAlignmentError.alignmentFailed) {
            _ = try LyricAlignmentAligner.align(
                lines: lines,
                tokens: tokens,
                duration: 10,
                simplifyChinese: false
            )
        }
    }

    @Test("统计字段：命中字符数与字符总数随对齐结果给出")
    func coverageFields() throws {
        let lines = [line("第一句歌词", 0), line("第二句歌词", 2)]
        let tokens = [token("第一句歌词", 0.2, 1.8), token("第二句歌词", 2.2, 3.8)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.matchedCharacters == 10)
        #expect(result.characterCount == 10)
        #expect(result.matchedCharacters <= result.characterCount)
    }

    @Test("告警：锚点不足（<3 行）时报告覆盖率偏低")
    func warnsWhenTooFewAnchors() throws {
        let lines = [
            line("甲乙丙丁戊己庚辛壬癸", 0),
            line("子丑寅卯辰巳午未申酉", 2),
            line("天地玄黄宇宙洪荒日月", 4),
            line("金木水火土风雨雷电霜", 6),
        ]
        let tokens = [token("甲乙丙丁戊己庚辛壬癸", 0.1, 1.9)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 20,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 1)
        #expect(result.warnings.contains { $0.contains("低质判据触发") })
    }

    @Test("告警：覆盖率与锚点都够时不提示低质")
    func noWarningWhenCoverageAndAnchorsPass() throws {
        let lines = [
            line("甲乙丙丁戊己庚辛壬癸", 0),
            line("子丑寅卯辰巳午未申酉", 2),
            line("天地玄黄宇宙洪荒日月", 4),
            line("金木水火土风雨雷电霜", 6),
            line("东南西北中春夏秋冬寒", 8),
        ]
        let tokens = [
            token("甲乙丙丁戊己庚辛壬癸", 0.1, 1.9),
            token("子丑寅卯辰巳午未申酉", 2.1, 3.9),
            token("天地玄黄宇宙洪荒日月", 4.1, 5.9),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 20,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 3)
        #expect(abs(Double(result.matchedCharacters) / Double(result.characterCount) - 0.6) < 0.0001)
        #expect(!result.warnings.contains { $0.contains("低质判据触发") })
    }

    // MARK: - P0-3 最短可读时长与后推

    @Test("连续短行：0.2s 闪烁被后推到 ≥0.8s，且严格单调")
    func shortHitsPushForward() throws {
        let lines = [line("甲乙", 0), line("丙丁", 0.2), line("戊己", 0.4)]
        let tokens = [
            token("甲乙", 0, 0.2),
            token("丙丁", 0.2, 0.4),
            token("戊己", 0.4, 0.6),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 30,
            simplifyChinese: false
        )

        for index in result.lines.indices {
            let current = result.lines[index]
            if index > 0 {
                #expect(current.start >= result.lines[index - 1].end - 0.001)
            }
            #expect(current.end - current.start >= 0.8 - 0.001)
        }
    }

    @Test("超长行：ASR 只命中开头 0.5s，输出仍给足 0.8s")
    func longLineGetsMinimumDisplayDuration() throws {
        let text = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏"
        let result = try LyricAlignmentAligner.align(
            lines: [line(text, 0)],
            tokens: [token(text, 0, 0.5)],
            duration: 30,
            simplifyChinese: false
        )

        #expect(result.lines.count == 1)
        #expect(result.lines[0].end - result.lines[0].start >= 0.8 - 0.001)
    }

    @Test("末段密集：受 duration limit 截断，不越过结尾")
    func denseTailClampsToDuration() throws {
        let lines = [line("甲乙", 8.6), line("丙丁", 8.8), line("戊己", 9.0)]
        let tokens = [
            token("甲乙", 9.0, 9.2),
            token("丙丁", 9.2, 9.4),
            token("戊己", 9.4, 9.6),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 9.5,
            simplifyChinese: false
        )

        for index in result.lines.indices {
            #expect(result.lines[index].start <= 9.5 + 0.001)
            #expect(result.lines[index].end <= 9.5 + 0.001)
            if index > 0 {
                #expect(result.lines[index].start >= result.lines[index - 1].end - 0.001)
            }
        }
    }

    // MARK: - 逐字时间（charTimings）

    @Test("逐字时间：数量 == 该行有效字符数，全部落在行内，start 单调不减，end > start")
    func charTimingsRespectLineBounds() throws {
        let lines = [
            line("第一句歌词", 0),
            line("第二句，歌词！", 2),
            line("第三句歌词", 4),
        ]
        let tokens = [
            token("第一句歌词", 0.2, 1.8),
            token("第二句歌词", 2.2, 3.6),
            token("第三句歌词", 4.4, 6),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        for (index, aligned) in result.lines.enumerated() {
            let expectedCount = LyricAlignmentTextNormalizer.normalizedCharacters(
                of: lines[index].text,
                simplifyChinese: false
            ).count
            let timings = try #require(aligned.charTimings)
            #expect(timings.count == expectedCount)
            for (offset, timing) in timings.enumerated() {
                #expect(timing.start >= aligned.start - 0.001)
                #expect(timing.end <= aligned.end + 0.001)
                #expect(timing.end - timing.start >= 0.01 - 0.0001)
                if offset > 0 {
                    #expect(timing.start >= timings[offset - 1].start - 0.0001)
                }
            }
        }
    }

    @Test("逐字时间：命中行的逐字时间贴 ASR，且不改变行级结果")
    func charTimingsFollowAsrTokens() throws {
        let text = "第一句歌词"
        let result = try LyricAlignmentAligner.align(
            lines: [line(text, 0)],
            tokens: [token(text, 1, 3)],
            duration: 10,
            simplifyChinese: false
        )

        let aligned = result.lines[0]
        let timings = try #require(aligned.charTimings)
        #expect(timings.count == 5)
        // token 内 5 字线性摊派：0.4s/字。
        #expect(abs(timings[0].start - 1) < 0.01)
        #expect(abs(timings[4].end - 3) < 0.05)
        // 行级结果与改动前一致（既有夹具口径）。
        #expect(abs(aligned.start - 1) < 0.02)
        #expect(abs(aligned.end - 3) < 0.02)
        #expect(abs(aligned.similarity - 1) < 0.001)
        #expect(!aligned.isInterpolated)
    }

    @Test("逐字时间：整行无命中的插值行按字符数等分，覆盖行首到行尾")
    func charTimingsSplitEvenlyForInterpolatedLine() throws {
        let lines = [line("春风吹过山岗", 0), line("夏雨落在窗前", 2), line("秋叶飘零无声", 4)]
        let tokens = [token("春风吹过山岗", 0, 2), token("秋叶飘零无声", 4, 6)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        let middle = result.lines[1]
        #expect(middle.isInterpolated)
        let count = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "夏雨落在窗前",
            simplifyChinese: false
        ).count
        let timings = try #require(middle.charTimings)
        #expect(timings.count == count)
        let step = (middle.end - middle.start) / Double(count)
        for (offset, timing) in timings.enumerated() {
            #expect(abs(timing.start - (middle.start + step * Double(offset))) < 0.001)
            #expect(abs(timing.end - (middle.start + step * Double(offset + 1))) < 0.001)
        }
        #expect(abs((timings.last?.end ?? 0) - middle.end) < 0.001)
    }

    @Test("逐字时间：无有效字符的行给 nil")
    func charTimingsNilForPunctuationOnlyLine() throws {
        let result = try LyricAlignmentAligner.align(
            lines: [line("第一句歌词", 0), line("…… —— ！？", 2)],
            tokens: [token("第一句歌词", 0, 2)],
            duration: 10,
            simplifyChinese: false
        )

        #expect(result.lines[1].charTimings == nil)
        #expect(result.lines[0].charTimings?.isEmpty == false)
    }

    @Test("窗口内 token 与 duration 同基准：0–207s 全部保留，不被夹掉")
    func windowTokensAreNotClamped() throws {
        // CUE 第 2 首：窗口长 207.36s，ASR 时间从窗口起点 0 计起。
        let lines = [
            line("第一句歌词", nil),
            line("第二句歌词", nil),
            line("第三句歌词", nil),
            line("第四句歌词", nil),
        ]
        let tokens = [
            token("第一句歌词", 0, 1.5),
            token("第二句歌词", 1.5, 3),
            token("第三句歌词", 205.5, 206.5),
            token("第四句歌词", 206.5, 207),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 207.36,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 4)
        #expect(result.lines.allSatisfy { !$0.isInterpolated })
        #expect(abs(result.lines[0].start - 0) < 0.02)
        #expect(abs(result.lines[1].start - 1.5) < 0.02)
        #expect(abs(result.lines[2].start - 205.5) < 0.02)
        #expect(abs(result.lines[3].start - 206.5) < 0.02)
        #expect(result.lines.allSatisfy { $0.end <= 207.36 + 0.001 })
    }

    // MARK: - DP 网格上限（fail-closed）

    @Test("注入小网格上限：必抛 alignmentTooLarge（不是 alignmentFailed）")
    func injectedGridLimitThrowsTooLarge() {
        let lines = [line("第一句歌词", 0), line("第二句歌词", 2)]
        let tokens = [token("第一句歌词", 0.2, 1.8), token("第二句歌词", 2.2, 3.8)]

        #expect(throws: LyricAlignmentError.alignmentTooLarge) {
            _ = try LyricAlignmentAligner.align(
                lines: lines,
                tokens: tokens,
                duration: 10,
                simplifyChinese: false,
                gridCellLimit: 1
            )
        }
    }

    @Test("网格边界：乘积 ≤ 上限通过，> 上限抛 alignmentTooLarge")
    func gridLimitBoundary() throws {
        let lines = [line("甲乙丙丁", 0)]
        let tokens = [token("甲乙丙丁", 0, 2)]
        // 参考 4 字符 × ASR 4 字符 = 16 格。
        let exact = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false,
            gridCellLimit: 16
        )
        #expect(exact.matchedCount == 1)

        #expect(throws: LyricAlignmentError.alignmentTooLarge) {
            _ = try LyricAlignmentAligner.align(
                lines: lines,
                tokens: tokens,
                duration: 10,
                simplifyChinese: false,
                gridCellLimit: 15
            )
        }
    }

    @Test("回归契约：默认网格上限覆盖 867s 真实样本 2283 × 4316")
    func defaultGridLimitCoversRealSample() {
        #expect(LyricAlignmentAligner.maxGridCells >= 2283 * 4316)
    }
}
