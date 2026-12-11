//
//  LyricLineOffsetTests.swift
//  TingFiTests
//
//  T3 歌词逐行微调：存储 / 解算 / 消费三层的 fail-closed 自证。
//
//  覆盖口径（每条断言都能变红 —— 见任务报告里的反向验证清单）：
//   1. 行标识：同文本重复行靠出现序号区分；文本改动后旧偏移不误命中
//   2. 量化 / 夹紧：±5s 边界、0.1s 步进、负时间夹紧、行序不变式
//   3. 复合：整体偏移 + 行偏移叠加顺序无关
//   4. 持久化：写 → 读回一致、reset(trackKey:) / resetAll()
//   5. 逐字：charTimings 平移后 LyricKaraokeProgress.filledCount 符合预期
//

import Foundation
import Testing

@testable import TingFi

struct LyricLineOffsetTests {
    // MARK: - 夹具

    /// 每个用例独立 UserDefaults suite 名（互不污染，也不写进本机真实偏好）。
    private func freshSuite(_ name: String) -> String {
        let suite = "com.daxmate.tingfi.tests.line-offset.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        return suite
    }

    /// 独立 suite 的 store（生产构造路径 = suiteName 注入）。
    private func freshStore(_ name: String) -> LyricLineOffsetStore {
        LyricLineOffsetStore(suiteName: freshSuite(name))
    }

    private func makeLines(_ timestamps: [TimeInterval], texts: [String]? = nil) -> [LyricsLine] {
        timestamps.enumerated().map { index, ts in
            LyricsLine(timestamp: ts, text: texts?[index] ?? "line \(index)")
        }
    }

    private func key(_ text: String, _ occurrence: Int) -> LyricLineOffsetKey {
        LyricLineOffsetKey(text: text, occurrence: occurrence)
    }

    // MARK: - 1. 行标识

    @Test("同一行文本重复出现时，用出现序号区分（偏移只落在那一次）")
    func repeatedTextUsesOccurrence() {
        let lines = makeLines([1, 2, 3], texts: ["La", "La", "La"])
        let keys = LyricLineOffsetResolution.keys(for: lines)
        #expect(keys.map(\.text) == ["La", "La", "La"])
        #expect(keys.map(\.occurrence) == [0, 1, 2])
        #expect(keys[0].storageKey != keys[1].storageKey)

        let offsets = [keys[1].storageKey: 0.5]
        let adjusted = LyricLineOffsetResolution.adjustedLines(lines, offsets: offsets)
        #expect(adjusted[0].timestamp == 1)
        #expect(abs((adjusted[1].timestamp ?? 0) - 2.5) < 0.0001)
        #expect(adjusted[2].timestamp == 3)
    }

    @Test("文本归一化：trim + 连续空白折叠 → 同一个键")
    func textNormalizationCollapsesWhitespace() {
        #expect(LyricLineOffsetResolution.normalizeText("  hello   world \n") == "hello world")
        let a = key(LyricLineOffsetResolution.normalizeText(" hello  world "), 0)
        let b = key(LyricLineOffsetResolution.normalizeText("hello world"), 0)
        #expect(a == b)
    }

    @Test("歌词文本改动后，旧偏移不误命中（键随文本变）")
    func changedTextDoesNotReuseOldOffset() {
        let oldKey = LyricLineOffsetResolution.keys(for: makeLines([1], texts: ["旧歌词"]))[0]
        let store = freshStore("text-change")
        store.setOffset(0.8, trackKey: "t1", line: oldKey)

        // 模拟重新对齐 / 换源：该行文本变了（行号仍为 0）
        let newLines = makeLines([1], texts: ["新歌词"])
        let adjusted = store.adjustedLines(newLines, trackKey: "t1")
        #expect(adjusted[0].timestamp == 1, "文本变了就不该套用旧偏移")
    }

    // MARK: - 2. 量化 / 夹紧 / 行序

    @Test("量化到 0.1s 步进，并夹在 ±5s")
    func quantizeSnapsAndClamps() {
        #expect(abs(LyricLineOffsetResolution.quantize(0.06) - 0.1) < 0.0001)
        #expect(abs(LyricLineOffsetResolution.quantize(0.04) - 0.0) < 0.0001)
        #expect(abs(LyricLineOffsetResolution.quantize(-0.06) + 0.1) < 0.0001)
        #expect(abs(LyricLineOffsetResolution.quantize(5.6) - 5.0) < 0.0001)
        #expect(abs(LyricLineOffsetResolution.quantize(-5.6) + 5.0) < 0.0001)
        #expect(LyricLineOffsetResolution.quantize(.nan) == 0)
        #expect(LyricLineOffsetResolution.quantize(.infinity) == 0)
    }

    @Test("存储层写入也夹紧：单行永不超出 ±5s")
    func storeClampsBeyondLimit() {
        let store = freshStore("clamp-limit")
        let line = key("a", 0)
        #expect(abs(store.setOffset(9.4, trackKey: "t", line: line) - 5.0) < 0.0001)
        #expect(abs(store.offset(trackKey: "t", line: line) - 5.0) < 0.0001)
        #expect(abs(store.nudge(-0.1, trackKey: "t", line: line) - 4.9) < 0.0001)
    }

    @Test("负偏移把行推到 0 之前时夹到 0（起点与逐字都不为负）")
    func negativeOffsetClampsAtZero() {
        let line = LyricsLine(
            timestamp: 0.2,
            text: "intro",
            charTimings: [
                LyricCharTiming(start: 0.2, end: 0.4),
                LyricCharTiming(start: 0.4, end: 0.6),
            ]
        )
        let key = LyricLineOffsetResolution.keys(for: [line])[0]
        let adjusted = LyricLineOffsetResolution.adjustedLines([line], offsets: [key.storageKey: -1.0])
        #expect(adjusted[0].timestamp == 0)
        #expect(adjusted[0].charTimings?.allSatisfy { $0.start >= 0 && $0.end >= 0 } == true)
    }

    @Test("行序不变式：正偏移不得越过下一行，负偏移不得早于上一行")
    func orderInvariantClampsToNeighbors() {
        let lines = makeLines([10, 10.3, 12])

        // ① 第一行 +1s 会越过下一行起点（10.3）→ 夹到 10.3
        let forward = LyricLineOffsetResolution.adjustedLines(
            lines,
            offsets: [LyricLineOffsetResolution.keys(for: lines)[0].storageKey: 1.0]
        )
        #expect(abs((forward[0].timestamp ?? 0) - 10.3) < 0.0001)

        // ② 中间行 -5s 会跑到第一行之前 → 夹到第一行起点（10）
        let backward = LyricLineOffsetResolution.adjustedLines(
            lines,
            offsets: [LyricLineOffsetResolution.keys(for: lines)[1].storageKey: -5.0]
        )
        #expect(abs((backward[1].timestamp ?? 0) - 10) < 0.0001)
        #expect(zip(backward, backward.dropFirst()).allSatisfy { ($0.timestamp ?? 0) <= ($1.timestamp ?? 0) })
    }

    @Test("无时间戳的行原样保留、不参与排序夹紧")
    func untimedLinesPassThrough() {
        let lines = [
            LyricsLine(timestamp: nil, text: "♪"),
            LyricsLine(timestamp: 5, text: "hello"),
        ]
        let keys = LyricLineOffsetResolution.keys(for: lines)
        let adjusted = LyricLineOffsetResolution.adjustedLines(lines, offsets: [keys[1].storageKey: 0.5])
        #expect(adjusted[0].timestamp == nil)
        #expect(abs((adjusted[1].timestamp ?? 0) - 5.5) < 0.0001)
    }

    // MARK: - 3. 复合（整体 + 行）

    @Test("整体偏移与行偏移叠加：顺序无关、等于两项相加")
    func globalAndLineOffsetComposeOrderIndependently() {
        let lineStart: TimeInterval = 10
        let lineOffset: TimeInterval = 0.4
        let globalOffset: TimeInterval = 0.2
        let a = LyricLineOffsetResolution.audioStartTime(
            lineStart: lineStart,
            lineOffset: lineOffset,
            globalOffset: globalOffset
        )
        let b = LyricLineOffsetResolution.audioStartTime(
            lineStart: lineStart,
            lineOffset: globalOffset,
            globalOffset: lineOffset
        )
        #expect(abs(a - 10.6) < 0.0001)
        #expect(abs(a - b) < 0.0001)

        // 与 adjustedLines 的实际结果一致（行偏移先落在行数组上，整体偏移仍在时间轴侧）
        let lines = makeLines([lineStart])
        let adjusted = LyricLineOffsetResolution.adjustedLines(
            lines,
            offsets: [LyricLineOffsetResolution.keys(for: lines)[0].storageKey: lineOffset]
        )
        let composed = (adjusted[0].timestamp ?? 0) + globalOffset
        #expect(abs(composed - a) < 0.0001)
    }

    // MARK: - 4. 持久化 / reset

    @Test("持久化往返：写 → 重建 store 读回一致（含文档形状）")
    func persistenceRoundTrip() {
        let suite = freshSuite("round-trip")
        let first = LyricLineOffsetStore(suiteName: suite)
        let key = self.key("chorus", 1)
        first.setOffset(0.4, trackKey: "stable-a", line: key)
        first.setOffset(-0.3, trackKey: "stable-b", line: self.key("verse", 0))

        let second = LyricLineOffsetStore(suiteName: suite)
        #expect(abs(second.offset(trackKey: "stable-a", line: key) - 0.4) < 0.0001)
        #expect(abs(second.offset(trackKey: "stable-b", line: self.key("verse", 0)) + 0.3) < 0.0001)

        let document = second.documentSnapshot()
        #expect(document.version == LyricLineOffsetStore.currentVersion)
        #expect(document.tracks.keys.sorted() == ["stable-a", "stable-b"])
        #expect(document.tracks["stable-a"]?.count == 1)
    }

    @Test("reset(trackKey:) 只清该曲；resetAll() 清全部（且持久化）")
    func resetScopes() {
        let suite = freshSuite("reset")
        let store = LyricLineOffsetStore(suiteName: suite)
        let key = self.key("a", 0)
        store.setOffset(0.5, trackKey: "t1", line: key)
        store.setOffset(0.5, trackKey: "t2", line: key)
        #expect(store.documentSnapshot().tracks.count == 2)

        store.reset(trackKey: "t1")
        #expect(store.offset(trackKey: "t1", line: key) == 0)
        #expect(abs(store.offset(trackKey: "t2", line: key) - 0.5) < 0.0001)
        // 重建后仍只剩 t2（reset 落了盘）
        #expect(LyricLineOffsetStore(suiteName: suite).documentSnapshot().tracks.keys.sorted() == ["t2"])

        store.resetAll()
        #expect(store.documentSnapshot().tracks.isEmpty)
        #expect(LyricLineOffsetStore(suiteName: suite).documentSnapshot().tracks.isEmpty)
    }

    @Test("偏移写 0 = 删除该行记录；该曲无记录时不落空表")
    func zeroOffsetRemovesRecord() {
        let store = freshStore("zero")
        let key = self.key("a", 0)
        store.setOffset(0.3, trackKey: "t", line: key)
        #expect(store.documentSnapshot().tracks["t"]?[key.storageKey] != nil)
        store.setOffset(0, trackKey: "t", line: key)
        #expect(store.documentSnapshot().tracks["t"] == nil)
    }

    @Test("解码失败 / 版本过高 → 回落空集，不崩")
    func corruptedDocumentFallsBackToEmpty() {
        let suite = freshSuite("corrupt")
        let storage = UserDefaults(suiteName: suite)
        storage?.set(Data([0x00, 0x01]), forKey: LyricLineOffsetStore.storageKey)
        #expect(LyricLineOffsetStore(suiteName: suite).documentSnapshot().tracks.isEmpty)

        let future = LyricLineOffsetDocument(version: LyricLineOffsetStore.currentVersion + 1, tracks: ["x": ["0\u{1F}a": 1.0]])
        if let data = try? JSONEncoder().encode(future) {
            storage?.set(data, forKey: LyricLineOffsetStore.storageKey)
        }
        #expect(LyricLineOffsetStore(suiteName: suite).documentSnapshot().tracks.isEmpty)
    }

    // MARK: - 5. 逐字平移

    @Test("charTimings 随行平移：filledCount 在平移前后差一个偏移量")
    func charTimingsShiftWithLine() {
        let line = LyricsLine(
            timestamp: 10,
            text: "abc",
            charTimings: [
                LyricCharTiming(start: 10.0, end: 10.4),
                LyricCharTiming(start: 10.4, end: 10.8),
                LyricCharTiming(start: 10.8, end: 11.2),
            ]
        )
        let key = LyricLineOffsetResolution.keys(for: [line])[0]
        let adjusted = LyricLineOffsetResolution.adjustedLines([line], offsets: [key.storageKey: 0.5])
        let timings = adjusted[0].charTimings ?? []
        #expect(timings.count == 3)
        #expect(abs(timings[0].start - 10.5) < 0.0001)

        // 播放时间 10.6：平移前已唱 2 字；平移后只唱到第 1 字
        #expect(LyricKaraokeProgress.filledCount(time: 10.6, timings: line.charTimings ?? []) == 2)
        #expect(LyricKaraokeProgress.filledCount(time: 10.6, timings: timings) == 1)
        // 平移后到 11.3（第三字起点）才唱满 3 字
        #expect(LyricKaraokeProgress.filledCount(time: 11.2, timings: timings) == 2)
        #expect(LyricKaraokeProgress.filledCount(time: 11.3, timings: timings) == 3)
    }

    @Test("被夹紧的行：逐字用实际位移（不脱离行起点）")
    func clampedLineKeepsCharTimingsAttached() {
        let line = LyricsLine(
            timestamp: 0.2,
            text: "ab",
            charTimings: [
                LyricCharTiming(start: 0.2, end: 0.4),
                LyricCharTiming(start: 0.4, end: 0.6),
            ]
        )
        let key = LyricLineOffsetResolution.keys(for: [line])[0]
        let adjusted = LyricLineOffsetResolution.adjustedLines([line], offsets: [key.storageKey: -1.0])
        let timings = adjusted[0].charTimings ?? []
        // 行起点夹到 0；逐字随之只平移 -0.2（实际位移），不会跑到 -0.8
        #expect(adjusted[0].timestamp == 0)
        #expect(abs(timings[0].start - 0.0) < 0.0001)
        #expect(abs(timings[1].start - 0.2) < 0.0001)
    }

    // MARK: - 6. 消费入口 / 展示文案

    @Test("adjustedLines：无曲目键 / 无偏移时原样返回；有偏移才平移")
    func adjustedLinesEntryContract() {
        let store = freshStore("entry")
        let lines = makeLines([1, 2])
        // 行标识的唯一入口：store 只是 resolution 的透传（禁第二实现）
        #expect(store.lineKeys(for: lines) == LyricLineOffsetResolution.keys(for: lines))
        #expect(store.adjustedLines(lines, trackKey: nil) == lines)
        #expect(store.adjustedLines(lines, trackKey: "unknown") == lines)

        let key = LyricLineOffsetResolution.keys(for: lines)[0]
        store.setOffset(0.5, trackKey: "t", line: key)
        let adjusted = store.adjustedLines(lines, trackKey: "t")
        #expect(abs((adjusted[0].timestamp ?? 0) - 1.5) < 0.0001)
        #expect(adjusted[1].timestamp == 2)
    }

    @Test("展示文案：带符号、一位小数（UI 与存储同口径）")
    func formattedOffset() {
        #expect(LyricLineOffsetResolution.formatted(0.3) == "+0.3s")
        #expect(LyricLineOffsetResolution.formatted(-0.2) == "-0.2s")
        #expect(LyricLineOffsetResolution.formatted(0) == "0.0s")
        #expect(LyricLineOffsetResolution.formatted(14) == "+5.0s")
    }
}
