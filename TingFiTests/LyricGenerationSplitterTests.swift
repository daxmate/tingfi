//
//  LyricGenerationSplitterTests.swift
//  TingFiTests
//
//  自制歌词切行纯逻辑：断行判据、短行合并、单调不重叠、plainText / LRC 格式。
//

import Foundation
import Testing

@testable import TingFi
struct LyricGenerationSplitterTests {
    // MARK: - 断行判据

    @Test("相邻 token 静默达到 lineGap 时断行")
    func splitsOnSilenceGap() {
        let tokens = [
            AsrToken(text: "Hello", start: 0, end: 1),
            AsrToken(text: "world", start: 1.2, end: 2),
            AsrToken(text: "Again", start: 3, end: 4),
        ]

        let lines = LyricGenerationSplitter.split(tokens: tokens)

        #expect(lines.count == 2)
        #expect(lines[0].text == "Hello world")
        #expect(lines[1].text == "Again")
        #expect(lines[0].start == 0)
        #expect(lines[1].start == 3)
    }

    @Test("当前行时长达到 maxLineDuration 时断行")
    func splitsOnMaxLineDuration() {
        var options = LyricGenerationSplitter.Options()
        options.maxLineDuration = 8
        options.lineGap = 100
        options.cjkMaxCharacters = 1000
        options.latinMaxCharacters = 1000
        let tokens = [
            AsrToken(text: "one two", start: 0, end: 4),
            AsrToken(text: "three four", start: 4, end: 8),
            AsrToken(text: "five six", start: 8, end: 12),
        ]

        let lines = LyricGenerationSplitter.split(tokens: tokens, options: options)

        #expect(lines.count == 2)
        #expect(lines[0].text == "one two three four")
        #expect(lines[1].text == "five six")
        #expect(lines[1].start == 8)
    }

    @Test("CJK 主导行按 20 字断行")
    func splitsOnCJKCharacterLimit() {
        var options = LyricGenerationSplitter.Options()
        options.maxLineDuration = 1000
        let text = String("春风又绿江南岸明月何时照我还故乡今夜思千里霜鬓明朝又一年".prefix(23))
        let tokens = text.enumerated().map { index, character in
            let start = Double(index) * 0.2
            return AsrToken(text: String(character), start: start, end: start + 0.15)
        }

        let lines = LyricGenerationSplitter.split(tokens: tokens, options: options)

        #expect(lines.count == 2)
        #expect(LyricGenerationSplitter.effectiveCharacterCount(in: lines[0].text) == 20)
        #expect(LyricGenerationSplitter.effectiveCharacterCount(in: lines[1].text) == 3)
    }

    @Test("拉丁主导行按 40 字符断行（不是 20）")
    func splitsOnLatinCharacterLimit() {
        var options = LyricGenerationSplitter.Options()
        options.maxLineDuration = 1000
        let tokens = (0 ..< 11).map { index in
            AsrToken(text: "word", start: Double(index), end: Double(index) + 1)
        }

        let lines = LyricGenerationSplitter.split(tokens: tokens, options: options)

        #expect(lines.count == 2)
        #expect(LyricGenerationSplitter.effectiveCharacterCount(in: lines[0].text) == 40)
        #expect(LyricGenerationSplitter.effectiveCharacterCount(in: lines[1].text) == 4)
    }

    @Test("token 含行尾标点时在该 token 后断行")
    func splitsOnLineEndingPunctuation() {
        let tokens = [
            AsrToken(text: "你好", start: 0, end: 1),
            AsrToken(text: "世界。", start: 1, end: 2),
            AsrToken(text: "再见", start: 2, end: 3),
        ]

        let lines = LyricGenerationSplitter.split(tokens: tokens)

        #expect(lines.count == 2)
        #expect(lines[0].text == "你好世界。")
        #expect(lines[1].text == "再见")
    }

    // MARK: - 短行与单调性

    @Test("有效字符少于 2 的短行向后合并")
    func mergesShortLineIntoNext() {
        let tokens = [
            AsrToken(text: "哦", start: 0, end: 0.5),
            AsrToken(text: "这是一个完整句子", start: 1.5, end: 3),
        ]

        let lines = LyricGenerationSplitter.split(tokens: tokens)

        #expect(lines.count == 1)
        #expect(lines[0].text == "哦这是一个完整句子")
        #expect(lines[0].start == 0)
        #expect(abs(lines[0].end - 3) < 0.0001)
    }

    @Test("输出按 start 升序且不重叠，行间保留 0.2s 间隔")
    func normalizesMonotonicNonOverlapping() {
        var options = LyricGenerationSplitter.Options()
        options.lineGap = 0.04
        let tokens = [
            AsrToken(text: "First line", start: 0, end: 2.95),
            AsrToken(text: "Second line", start: 3, end: 4),
        ]

        let lines = LyricGenerationSplitter.split(tokens: tokens, options: options)

        #expect(lines.count == 2)
        #expect(lines[0].start < lines[1].start)
        #expect(lines[0].end <= lines[1].start)
        #expect(abs((lines[1].start - lines[0].end) - 0.2) < 0.0001)
        #expect(lines[0].end >= lines[0].start)
    }

    // MARK: - 文本输出

    @Test("plainText 按行序用换行拼接")
    func plainTextJoinsLines() {
        let lines = [
            GeneratedLyricLine(text: "Hello", start: 0, end: 1),
            GeneratedLyricLine(text: "World", start: 61.23, end: 62.5),
        ]

        #expect(LyricGenerationSplitter.plainText(from: lines) == "Hello\nWorld")
    }

    @Test("LRC 使用 [mm:ss.xx]、百分秒两位、按行序输出")
    func lrcFormatsTimestamps() {
        let lines = [
            GeneratedLyricLine(text: "Hello", start: 0, end: 1),
            GeneratedLyricLine(text: "World", start: 61.23, end: 62.5),
        ]

        #expect(LyricGenerationSplitter.lrc(from: lines) == "[00:00.00] Hello\n[01:01.23] World")
    }

    @Test("LRC 分钟不折回 60，超过一小时继续累加")
    func lrcKeepsMinutesOverAnHour() {
        let lines = [GeneratedLyricLine(text: "Late", start: 3725.5, end: 3726)]

        #expect(LyricGenerationSplitter.lrc(from: lines) == "[62:05.50] Late")
    }
}
