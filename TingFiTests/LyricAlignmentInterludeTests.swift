//
//  LyricAlignmentInterludeTests.swift
//  TingFiTests
//
//  间奏感知插值（P1-2）：缺口内 token 能切出多段演唱簇时，未命中行落在簇并集上；
//  无 token / 单簇 / 覆盖不足时退回旧线性均分（既有行为不变）。
//

import Foundation
import Testing

@testable import TingFi
struct LyricAlignmentInterludeTests {
    private func line(_ text: String, _ prior: TimeInterval?) -> LyricAlignmentAligner.LineInput {
        LyricAlignmentAligner.LineInput(text: text, priorStart: prior)
    }

    private func token(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> AsrToken {
        AsrToken(text: text, start: start, end: end)
    }

    @Test("20s 间奏：三行未命中歌词落在 30–35s 的演唱簇，不落进静音")
    func interludeKeepsLinesInsideSingingClusters() throws {
        let lines = [
            line("春风吹过山岗", 10),
            line("夏雨落在窗前", 20),
            line("秋叶飘零无声", 25),
            line("冬雪覆盖青松", 30),
            line("往事随风而去", 35),
        ]
        // 30–31 与 34–35 两段人声（中间 3s 静音 → 两个簇）。
        let tokens = [
            token("春风吹过山岗", 10, 12),
            token("嗯", 30, 31),
            token("嗯", 34, 35),
            token("往事随风而去", 35, 37),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 60,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 2)
        for index in 1 ... 3 {
            let aligned = result.lines[index]
            #expect(aligned.isInterpolated)
            // 旧线性均分会从 12s 起摊到整段间奏（首行 12s）；这里必须贴到 30s 之后。
            #expect(aligned.start >= 30 - 0.001)
            #expect(aligned.start <= 35 + 0.001)
        }
        #expect(result.lines[1].start >= result.lines[0].end - 0.001)
    }

    @Test("无 token 的缺口：与旧线性均分逐值一致")
    func noTokensKeepsLinearDistribution() throws {
        let lines = [
            line("春风吹过山岗", 0),
            line("夏雨落在窗前", 1),
            line("秋叶飘零无声", 1.5),
            line("冬雪覆盖青松", 4),
        ]
        let tokens = [token("春风吹过山岗", 0, 2), token("冬雪覆盖青松", 4, 6)]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        // 缺口 [2, 4]，两行等权重（6 字 / 6 字）→ 各 1s。
        #expect(abs(result.lines[1].start - 2) < 0.001)
        #expect(abs(result.lines[2].start - 3) < 0.001)
    }

    @Test("只有一个演唱簇：退回旧线性均分（不把行压进簇里）")
    func singleClusterFallsBackToLinear() throws {
        let lines = [
            line("春风吹过山岗", 0),
            line("夏雨落在窗前", 1),
            line("秋叶飘零无声", 1.5),
            line("冬雪覆盖青松", 4),
        ]
        let tokens = [
            token("春风吹过山岗", 0, 2),
            token("嗯嗯", 2.6, 3.4),
            token("冬雪覆盖青松", 4, 6),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        #expect(abs(result.lines[1].start - 2) < 0.001)
        #expect(abs(result.lines[2].start - 3) < 0.001)
    }

    @Test("行数多于簇内容量：仍严格单调不重叠")
    func crowdedClustersStayMonotonic() throws {
        let lines = [
            line("春风吹过山岗", 10),
            line("夏雨落在窗前", 20),
            line("秋叶飘零无声", 21),
            line("冬雪覆盖青松", 22),
            line("往事随风而去", 23),
            line("旧梦藏在心底", 24),
            line("孤舟驶向远方", 35),
        ]
        let tokens = [
            token("春风吹过山岗", 10, 12),
            token("嗯", 30, 31),
            token("嗯", 34, 35),
            token("孤舟驶向远方", 35, 37),
        ]

        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 60,
            simplifyChinese: false
        )

        #expect(result.matchedCount == 2)
        for index in 1 ... 5 {
            #expect(result.lines[index].start >= 30 - 0.001)
            #expect(result.lines[index].start >= result.lines[index - 1].end - 0.001)
            #expect(result.lines[index].end > result.lines[index].start)
        }
    }
}
