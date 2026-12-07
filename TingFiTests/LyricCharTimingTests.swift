//
//  LyricCharTimingTests.swift
//  TingFiTests
//
//  逐字时间的**粒度**回归：中文 / 日文 / 韩文按字，拉丁等按词（整词同刻点亮）。
//  纯逻辑（对齐器 + 逐字构建器 + 进度函数），不碰 ASR / 渲染。
//

import Foundation
import Testing

@testable import TingFi

struct LyricCharTimingTests {
    private func line(_ text: String, _ prior: TimeInterval?) -> LyricAlignmentAligner.LineInput {
        LyricAlignmentAligner.LineInput(text: text, priorStart: prior)
    }

    private func token(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> AsrToken {
        AsrToken(text: text, start: start, end: end)
    }

    private func timings(
        line text: String,
        tokens: [AsrToken],
        duration: TimeInterval = 10
    ) throws -> (line: AlignedLyricLine, timings: [LyricCharTiming]) {
        let result = try LyricAlignmentAligner.align(
            lines: [line(text, nil)],
            tokens: tokens,
            duration: duration,
            simplifyChinese: false
        )
        let aligned = result.lines[0]
        let timings = try #require(aligned.charTimings)
        return (aligned, timings)
    }

    // MARK: - 脚本判据

    @Test("脚本判据：Han / 假名 / Hangul 为音节文字，拉丁 / 西里尔 / 泰文 / 阿拉伯文不是")
    func syllabicScriptClassification() {
        for character in ["字", "〇", "あ", "ア", "한"] {
            #expect(LyricAlignmentAligner.isSyllabicScript(Character(character)))
        }
        for character in ["a", "Z", "é", "д", "ก", "ع", "1"] {
            #expect(!LyricAlignmentAligner.isSyllabicScript(Character(character)))
        }
    }

    // MARK: - 按词

    @Test("英文按词：词内字母 start 完全相同，词间递增，词首 start == token.start")
    func englishWordsShareStart() throws {
        let words: [(String, TimeInterval, TimeInterval)] = [
            ("hello", 0, 0.6),
            ("world", 0.7, 1.4),
            ("again", 1.5, 2.3),
        ]
        let result = try timings(
            line: "hello world again",
            tokens: words.map { token($0.0, $0.1, $0.2) }
        )
        let timings = result.timings
        #expect(timings.count == 15)

        var offset = 0
        for (word, start, end) in words {
            let wordTimings = Array(timings[offset ..< offset + word.count])
            for timing in wordTimings {
                #expect(abs(timing.start - start) < 1e-9)
                #expect(abs(timing.end - end) < 1e-9)
            }
            if offset > 0 {
                #expect(timings[offset].start > timings[offset - 1].start)
            }
            offset += word.count
        }
        // 第 2 个词首字母 start == 该 token 的 start。
        #expect(abs(timings[5].start - 0.7) < 1e-9)
    }

    // MARK: - 按字（回归锁）

    @Test("中文仍按字：逐字 start 严格递增，token 内线性摊派")
    func chineseStaysPerCharacter() throws {
        let result = try timings(line: "第一句歌词", tokens: [token("第一句歌词", 1, 3)])
        let timings = result.timings
        #expect(timings.count == 5)
        for offset in timings.indices {
            #expect(abs(timings[offset].start - (1 + 0.4 * Double(offset))) < 0.01)
            if offset > 0 {
                #expect(timings[offset].start > timings[offset - 1].start)
            }
        }
        // 同一 token 的字符不得退化成「同刻」——防有人把分流写成全量按词。
        #expect(Set(timings.map(\.start)).count == timings.count)
    }

    // MARK: - 混排

    @Test("混排行：中文按字、英文按词，各自遵守")
    func mixedLineRespectsBothGranularities() throws {
        let result = try timings(
            line: "我爱你 baby",
            tokens: [token("我爱你", 0, 0.9), token("baby", 1.2, 2)]
        )
        let timings = result.timings
        #expect(timings.count == 7)

        // 中文部分：0 / 0.3 / 0.6，严格递增。
        for offset in 0 ..< 3 {
            #expect(abs(timings[offset].start - (0.3 * Double(offset))) < 0.01)
            if offset > 0 {
                #expect(timings[offset].start > timings[offset - 1].start)
            }
        }
        // 英文部分：整词 1.2–2.0。
        for offset in 3 ..< 7 {
            #expect(abs(timings[offset].start - 1.2) < 1e-9)
            #expect(abs(timings[offset].end - 2) < 1e-9)
        }
    }

    // MARK: - 收口不变量

    @Test("收口不变量：start 单调不减、end >= start + 0.01、全部落在行内")
    func closureInvariantsHold() throws {
        let lines = [
            line("hello world", 0),
            line("第一句歌词", 2),
            line("未命中插值行", nil),
            line("again", 6),
        ]
        let tokens = [
            token("hello", 0, 0.5),
            token("world", 0.6, 1.2),
            token("第一句歌词", 2, 3.8),
            token("again", 6.1, 6.8),
        ]
        let result = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: 10,
            simplifyChinese: false
        )

        for aligned in result.lines {
            let timings = try #require(aligned.charTimings)
            #expect(!timings.isEmpty)
            for (offset, timing) in timings.enumerated() {
                #expect(timing.start >= aligned.start - 1e-9)
                #expect(timing.end <= aligned.end + 1e-9)
                #expect(timing.end - timing.start >= 0.01 - 1e-9)
                if offset > 0 {
                    #expect(timing.start >= timings[offset - 1].start)
                }
            }
        }
    }

    // MARK: - 进度语义

    @Test("filledCount 语义不变：按词行整词点亮，计数落在词边界")
    func filledCountLandsOnWordBoundaries() throws {
        let result = try timings(
            line: "hello world again",
            tokens: [token("hello", 0, 0.6), token("world", 0.7, 1.4), token("again", 1.5, 2.3)]
        )
        let timings = result.timings

        // 词首：整词同时点亮；词间静音处停在上一词末尾。
        #expect(LyricKaraokeProgress.filledCount(time: 0, timings: timings) == 5)
        #expect(LyricKaraokeProgress.filledCount(time: 0.65, timings: timings) == 5)
        #expect(LyricKaraokeProgress.filledCount(time: 0.7, timings: timings) == 10)
        #expect(LyricKaraokeProgress.filledCount(time: 1.4, timings: timings) == 10)
        #expect(LyricKaraokeProgress.filledCount(time: 1.5, timings: timings) == 15)
        #expect(LyricKaraokeProgress.filledCount(time: 2.3, timings: timings) == 15)
        #expect(LyricKaraokeProgress.filledCount(time: -0.1, timings: timings) == 0)
    }
}
