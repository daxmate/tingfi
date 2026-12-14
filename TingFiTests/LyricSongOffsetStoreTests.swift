//
//  LyricSongOffsetStoreTests.swift
//  TingFiTests
//
//  T3.1 歌词整首偏移：存储 / 解算 / 叠加三层的 fail-closed 自证。
//
//  覆盖口径（每条断言都能变红 —— 见任务报告里的反向验证清单）：
//   1. 按曲隔离：调一首歌不影响别的歌（这正是本次要修的 bug）
//   2. 量化 / 夹紧：±5s 边界、0.1s 步进、0 = 删记录
//   3. 持久化：写 → 读回一致、reset(trackKey:) / resetAll()
//   4. 容错：解码失败 / 高版本回落空集
//   5. 通知：写入后广播 .lyricSongOffsetDidChange（object = trackKey）
//   6. 解算：uniform shift、负方向夹到最早一行 = 0、逐字一起平移、空输入原样
//   7. 叠加：行偏移 + 整首偏移顺序无关（加法律）
//

import Foundation
import Testing

@testable import TingFi

private actor SongOffsetNotificationCounter {
    private(set) var objects: [String] = []

    func record(_ object: String?) {
        objects.append(object ?? "<nil>")
    }
}

@MainActor
@Suite("LyricSongOffsetStore：整首偏移", .serialized)
struct LyricSongOffsetStoreTests {
    // MARK: - 夹具

    private func freshSuite(_ name: String) -> String {
        let suite = "com.daxmate.tingfi.tests.song-offset.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        return suite
    }

    private func freshStore(_ name: String) -> LyricSongOffsetStore {
        LyricSongOffsetStore(suiteName: freshSuite(name))
    }

    private func makeLines(_ timestamps: [TimeInterval], texts: [String]? = nil) -> [LyricsLine] {
        timestamps.enumerated().map { index, ts in
            LyricsLine(timestamp: ts, text: texts?[index] ?? "line \(index)")
        }
    }

    // MARK: - 1. 按曲隔离

    @Test("按曲隔离：调一首歌不影响别的歌")
    func tracksAreIsolated() {
        let store = freshStore("isolation")
        store.setOffset(0.7, trackKey: "trackA")
        #expect(abs(store.offset(trackKey: "trackA") - 0.7) < 0.0001)
        #expect(store.offset(trackKey: "trackB") == 0)
        store.setOffset(-0.4, trackKey: "trackB")
        #expect(abs(store.offset(trackKey: "trackA") - 0.7) < 0.0001)
        #expect(abs(store.offset(trackKey: "trackB") + 0.4) < 0.0001)
        #expect(store.documentSnapshot().tracks.count == 2)
    }

    @Test("空 trackKey 不写入")
    func emptyTrackKeyIsIgnored() {
        let store = freshStore("empty-key")
        store.setOffset(1.0, trackKey: "")
        #expect(store.offset(trackKey: "") == 0)
        #expect(store.documentSnapshot().tracks.isEmpty)
    }

    // MARK: - 2. 量化 / 夹紧

    @Test("量化到 0.1s 步进；store 落盘夹 ±5s（quantize 本身不夹）")
    func quantizeThenStoreCapsMagnitude() {
        let store = freshStore("quantize")
        #expect(store.setOffset(0.04, trackKey: "q") == 0)
        #expect(store.setOffset(0.05, trackKey: "q") == 0.1)
        #expect(abs(store.setOffset(0.26, trackKey: "q") - 0.3) < 0.0001)
        // 唯一写入入口必须夹：直接传越界值也只落 ±5
        #expect(store.setOffset(9.0, trackKey: "q") == 5.0)
        #expect(store.setOffset(-9.0, trackKey: "q") == -5.0)
        #expect(store.setOffset(.nan, trackKey: "q") == 0)
        // 量化本身只舍入（合成「已提交 + 增量」时不能提前截断）
        #expect(abs(LyricSongOffsetResolution.quantize(9.0) - 9.0) < 0.0001)
        #expect(LyricSongOffsetResolution.maximumMagnitude == 5.0)
    }

    @Test("nudge 在当前值上累加（不漂移）")
    func nudgeAccumulates() {
        let store = freshStore("nudge")
        store.setOffset(0.3, trackKey: "n")
        #expect(store.nudge(0.1, trackKey: "n") == 0.4)
        #expect(store.nudge(-0.5, trackKey: "n") == -0.1)
        #expect(store.offset(trackKey: "n") == -0.1)
    }

    // MARK: - 3. 0 = 删记录 / reset

    @Test("归零 = 删掉该曲记录（文档不残留 0 值）")
    func zeroRemovesRecord() {
        let store = freshStore("zero")
        store.setOffset(0.5, trackKey: "t")
        #expect(store.documentSnapshot().tracks["t"] != nil)
        store.setOffset(0, trackKey: "t")
        #expect(store.documentSnapshot().tracks.isEmpty)
        #expect(store.offset(trackKey: "t") == 0)
    }

    @Test("clear(trackKey:) 只清该曲；resetAll 清空全部")
    func clearAndResetAll() {
        let store = freshStore("clear")
        store.setOffset(0.5, trackKey: "a")
        store.setOffset(-1.0, trackKey: "b")
        store.clear(trackKey: "a")
        #expect(store.documentSnapshot().tracks.keys.sorted() == ["b"])
        store.resetAll()
        #expect(store.documentSnapshot().tracks.isEmpty)
        #expect(store.offset(trackKey: "b") == 0)
    }

    // MARK: - 4. 容错 / 落盘

    @Test("写盘后可读回（同一 suite 新实例）")
    func persistsAcrossInstances() {
        let suite = freshSuite("persist")
        LyricSongOffsetStore(suiteName: suite).setOffset(1.2, trackKey: "p")
        let reloaded = LyricSongOffsetStore(suiteName: suite)
        #expect(abs(reloaded.offset(trackKey: "p") - 1.2) < 0.0001)
        #expect(reloaded.documentSnapshot().version == LyricSongOffsetStore.currentVersion)
    }

    @Test("解码失败 / 版本过高 → 回落空集（不崩）")
    func corruptedOrFutureDocumentFallsBack() {
        let suite = freshSuite("fallback")
        let storage = UserDefaults(suiteName: suite)
        storage?.set(Data([0x00, 0x01]), forKey: LyricSongOffsetStore.storageKey)
        #expect(LyricSongOffsetStore(suiteName: suite).documentSnapshot().tracks.isEmpty)

        let future = LyricSongOffsetDocument(
            version: LyricSongOffsetStore.currentVersion + 1,
            tracks: ["x": 1.0]
        )
        if let data = try? JSONEncoder().encode(future) {
            storage?.set(data, forKey: LyricSongOffsetStore.storageKey)
        }
        #expect(LyricSongOffsetStore(suiteName: suite).documentSnapshot().tracks.isEmpty)
    }

    // MARK: - 5. 通知

    @Test("写入 / 清空都会广播（object = trackKey，空串 = 全量）")
    func postsChangeNotification() async throws {
        let store = freshStore("notify")
        let counter = SongOffsetNotificationCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: .lyricSongOffsetDidChange,
            object: nil,
            queue: nil
        ) { note in
            let object = note.object as? String
            Task { await counter.record(object) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        store.setOffset(0.4, trackKey: "song-1")
        try await Task.sleep(nanoseconds: 100_000_000)
        let afterSet = await counter.objects
        #expect(afterSet == ["song-1"])

        store.resetAll()
        try await Task.sleep(nanoseconds: 100_000_000)
        let afterReset = await counter.objects
        #expect(afterReset == ["song-1", ""])
    }

    @Test("没有真实改动时不广播（resetAll 空集）")
    func resetAllOnEmptyDocumentIsSilent() async throws {
        let store = freshStore("quiet")
        let counter = SongOffsetNotificationCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: .lyricSongOffsetDidChange,
            object: nil,
            queue: nil
        ) { note in
            let object = note.object as? String
            Task { await counter.record(object) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        store.resetAll()
        try await Task.sleep(nanoseconds: 100_000_000)
        let objects = await counter.objects
        #expect(objects.isEmpty)
    }

    // MARK: - 6. 解算

    @Test("整首平移：所有行与逐字一起挪")
    func uniformShiftMovesAllLinesAndCharTimings() {
        let lines = [
            LyricsLine(
                timestamp: 1.0,
                text: "a",
                charTimings: [LyricCharTiming(start: 1.0, end: 1.5)]
            ),
            LyricsLine(timestamp: 2.0, text: "b"),
            LyricsLine(timestamp: nil, text: "no-ts"),
        ]
        let shifted = LyricSongOffsetResolution.adjustedLines(lines, offset: 0.5)
        #expect(shifted[0].timestamp == 1.5)
        #expect(shifted[1].timestamp == 2.5)
        #expect(shifted[2].timestamp == nil, "无时间戳行原样保留")
        #expect(shifted[0].charTimings?.first?.start == 1.5)
        #expect(shifted[0].charTimings?.first?.end == 2.0)
        #expect(shifted.map(\.text) == ["a", "b", "no-ts"], "行序与文本不变")
    }

    @Test("负方向夹紧：最早一行不早于 0")
    func negativeShiftIsClampedAtZero() {
        let lines = makeLines([0.3, 2.0])
        #expect(LyricSongOffsetResolution.clamped(-3.0, lines: lines) == -0.3)
        let shifted = LyricSongOffsetResolution.adjustedLines(lines, offset: -3.0)
        #expect(shifted[0].timestamp == 0)
        #expect(abs((shifted[1].timestamp ?? 0) - 1.7) < 0.0001)
        // 正方向不夹
        #expect(LyricSongOffsetResolution.clamped(3.0, lines: lines) == 3.0)
    }

    @Test("空输入 / 零偏移 → 原样返回（零拷贝）")
    func emptyOrZeroOffsetIsIdentity() {
        #expect(LyricSongOffsetResolution.adjustedLines([], offset: 1.0).isEmpty)
        let lines = makeLines([1.0, 2.0])
        #expect(LyricSongOffsetResolution.adjustedLines(lines, offset: 0) == lines)
        // store 层：无记录的曲目也原样返回
        let store = freshStore("identity")
        #expect(store.adjustedLines(lines, trackKey: "none") == lines)
        #expect(store.adjustedLines(lines, trackKey: nil) == lines)
    }

    // MARK: - 7. 与行偏移叠加

    @Test("行偏移 + 整首偏移：生效起点 = 原起点 + 行偏移 + 整首偏移（顺序无关）")
    func lineAndSongOffsetsAreCommutative() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let keys = LyricLineOffsetResolution.keys(for: lines)
        let lineOffsets = [keys[1].storageKey: 0.4]
        let songOffset: TimeInterval = -0.2

        let combined = LyricTimingAdjustment.adjustedLines(
            lines,
            lineOffsets: lineOffsets,
            songOffset: songOffset
        )
        #expect(abs((combined[0].timestamp ?? 0) - 0.8) < 0.0001)
        #expect(abs((combined[1].timestamp ?? 0) - 3.2) < 0.0001)
        #expect(abs((combined[2].timestamp ?? 0) - 4.8) < 0.0001)

        // 反向顺序：先整首、再逐行 → 同一结果（本用例远离 0，无夹紧干扰）
        let songFirst = LyricSongOffsetResolution.adjustedLines(lines, offset: songOffset)
        let songThenLine = LyricLineOffsetResolution.adjustedLines(songFirst, offsets: lineOffsets)
        #expect(songThenLine.map(\.timestamp) == combined.map(\.timestamp))
    }

    @Test("formatted 口径与行偏移一致（0.1s 一位小数）")
    func formattedMatchesLineOffsetFormat() {
        #expect(LyricSongOffsetResolution.formatted(0.3) == "+0.3s")
        #expect(LyricSongOffsetResolution.formatted(-0.2) == "-0.2s")
        #expect(LyricSongOffsetResolution.formatted(0) == "0.0s")
        // 约定范围内（±5s）两处显示一致
        #expect(LyricSongOffsetResolution.formatted(-5) == "-5.0s")
        #expect(LyricLineOffsetResolution.formatted(-5) == "-5.0s")
    }
}
