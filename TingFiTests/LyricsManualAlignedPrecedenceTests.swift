//
//  LyricsManualAlignedPrecedenceTests.swift
//  TingFiTests
//
//  回归：手动歌词曲目也要吃到与它同源的 aligned 产物（逐字高亮）。
//
//  背景（2026-12-08 真机实锤）：Count on Me（Connie Talbot）手动指定过歌词，
//  `LyricsManager.getLyrics` 在链路最前面直接 return manual，aligned 产物根本读不到；
//  手动歌词没有 charTimings、行时间还是旧的 → 渲染层 fail-safe 退回整行同色。
//  口径不变：手动歌词优先；只有 aligned 与手动歌词**同源**（isStaleAligned == false）
//  时才采用 aligned 的时间轴与 charTimings。
//
//  说明：用 `LyricsManager(manualOverridesForTesting:)` 独立实例预置手动歌词，
//  不注入全局 `manualLyricsDirectoryOverride`（LyricsSearchTests 共用该静态槽，注入会互相污染），
//  也不读写真实沙盒。aligned 目录经 `AlignedLyricsStore.directoryOverride` 注入临时目录，
//  并与 LyricsManagerCacheTests 共用进程级槽锁。
//

import Foundation
import Testing

@testable import TingFi

@Suite(.serialized)
struct LyricsManualAlignedPrecedenceTests {
    // MARK: - 用例

    @Test("手动歌词 + 同源 aligned → 采用 aligned 的时间轴与逐字时间")
    func sameSourceAlignedIsUsed() async throws {
        let dirs = try await makeAlignedDir()
        defer { dirs.restore() }
        let stableId = "manual-aligned-same-\(UUID().uuidString)"
        let texts = ["Count on me", "Count on me, count on you"]

        // 手动歌词：旧时间轴、无逐字时间（用户从搜索页选中时的原样）。
        let manual = makeLyrics(texts, timestamps: [1, 2])
        // aligned：同名文本、对齐后的时间轴 + 逐字时间。
        try AlignedLyricsStore.shared.write(
            makeLyrics(texts, timestamps: [111, 112], charTimings: true),
            forStableId: stableId
        )

        let manager = LyricsManager(manualOverridesForTesting: [stableId: manual])
        let fetched = await manager.getLyrics(for: makeTrack(stableId))
        let result = try #require(fetched)

        #expect(result.syncedLyrics.map(\.text) == texts)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 111) < 0.001)
        #expect(abs((result.syncedLyrics[1].timestamp ?? -1) - 112) < 0.001)
        // 逐字时间来自 aligned（手动歌词自身没有）
        let timings = try #require(result.syncedLyrics[0].charTimings)
        #expect(!timings.isEmpty)
        // 产物仍保留：采用 aligned 不等于消费/作废它
        #expect(try AlignedLyricsStore.shared.read(forStableId: stableId) != nil)
    }

    @Test("手动歌词 + 不同源 aligned → 作废 aligned、返回手动歌词原文")
    func staleAlignedIsInvalidatedWithManual() async throws {
        let dirs = try await makeAlignedDir()
        defer { dirs.restore() }
        let stableId = "manual-aligned-stale-\(UUID().uuidString)"
        let manualTexts = ["手动指定的第一句", "手动指定的第二句"]
        let alignedTexts = ["旧对齐的第一句", "旧对齐的第二句"]

        let manual = makeLyrics(manualTexts, timestamps: [1, 2])
        try AlignedLyricsStore.shared.write(
            makeLyrics(alignedTexts, timestamps: [111, 112], charTimings: true),
            forStableId: stableId
        )

        let manager = LyricsManager(manualOverridesForTesting: [stableId: manual])
        let fetched = await manager.getLyrics(for: makeTrack(stableId))
        let result = try #require(fetched)

        // 手动歌词优先：原文 + 原时间轴；不同源的 aligned 不能顶上来
        #expect(result.syncedLyrics.map(\.text) == manualTexts)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 1) < 0.001)
        #expect(result.syncedLyrics[0].charTimings == nil)
        // 过期产物照旧作废（不能因为 manual 存在就跳过）
        #expect(try AlignedLyricsStore.shared.read(forStableId: stableId) == nil)
    }

    @Test("只有手动歌词 → 返回手动歌词")
    func manualOnlyIsReturned() async throws {
        let dirs = try await makeAlignedDir()
        defer { dirs.restore() }
        let stableId = "manual-aligned-none-\(UUID().uuidString)"
        let texts = ["没有对齐过的第一句", "没有对齐过的第二句"]

        let manual = makeLyrics(texts, timestamps: [3, 4])
        let manager = LyricsManager(manualOverridesForTesting: [stableId: manual])
        let fetched = await manager.getLyrics(for: makeTrack(stableId))
        let result = try #require(fetched)

        #expect(result.syncedLyrics.map(\.text) == texts)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 3) < 0.001)
        #expect(result.syncedLyrics[0].charTimings == nil)
    }

    @Test("恢复原时间轴后 → 回到手动歌词原文与原时间轴")
    func revertRestoresManualTimeline() async throws {
        let dirs = try await makeAlignedDir()
        defer { dirs.restore() }
        let stableId = "manual-aligned-revert-\(UUID().uuidString)"
        let texts = ["恢复前的第一句", "恢复前的第二句"]

        let manual = makeLyrics(texts, timestamps: [5, 6])
        try AlignedLyricsStore.shared.write(
            makeLyrics(texts, timestamps: [555, 556], charTimings: true),
            forStableId: stableId
        )
        let manager = LyricsManager(manualOverridesForTesting: [stableId: manual])

        // 同源 → 先走 aligned
        let alignedRun = await manager.getLyrics(for: makeTrack(stableId))
        #expect(abs((alignedRun?.syncedLyrics[0].timestamp ?? -1) - 555) < 0.001)

        // 恢复原时间轴 = LyricAlignmentController.revert 删产物 + defaultLyricsChanged 清缓存
        try AlignedLyricsStore.shared.delete(forStableId: stableId)
        await manager.invalidateLyrics(forStableId: stableId)

        let reverted = await manager.getLyrics(for: makeTrack(stableId))
        let result = try #require(reverted)
        #expect(result.syncedLyrics.map(\.text) == texts)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 5) < 0.001)
        #expect(result.syncedLyrics[0].charTimings == nil)
    }

    @Test("WebDAV stableId（含冒号）：aligned 写入/读回/revert 键合法，恢复后回落手动歌词")
    func webdavStableIdAlignedRoundTrip() async throws {
        let dirs = try await makeAlignedDir()
        defer { dirs.restore() }
        let stableId = "webdav:nas.local-8081:" + String(repeating: "a", count: 64)
        let texts = ["WebDAV 第一句", "WebDAV 第二句"]
        let manual = makeLyrics(texts, timestamps: [5, 6])
        try AlignedLyricsStore.shared.write(
            makeLyrics(texts, timestamps: [555, 556], charTimings: true),
            forStableId: stableId
        )
        #expect(AlignedLyricsStore.isValidStableId(stableId))
        #expect(AlignedLyricsStore.shared.fileURL(forStableId: stableId)?.lastPathComponent == "\(stableId).json")

        let manager = LyricsManager(manualOverridesForTesting: [stableId: manual])
        let track = Track(stableId: stableId, title: "WebDAV 对齐测试", path: "music/a.mp3")
        let alignedRun = await manager.getLyrics(for: track)
        #expect(abs((alignedRun?.syncedLyrics[0].timestamp ?? -1) - 555) < 0.001)
        #expect(alignedRun?.syncedLyrics[0].charTimings != nil)

        // 恢复原时间轴：删除 aligned 产物 + 清缓存 → 回落原歌词。
        try AlignedLyricsStore.shared.delete(forStableId: stableId)
        await manager.invalidateLyrics(forStableId: stableId)
        let reverted = await manager.getLyrics(for: track)
        let result = try #require(reverted)
        #expect(result.syncedLyrics.map(\.text) == texts)
        #expect(abs((result.syncedLyrics[0].timestamp ?? -1) - 5) < 0.001)
        #expect(result.syncedLyrics[0].charTimings == nil)
        #expect(try AlignedLyricsStore.shared.read(forStableId: stableId) == nil)
    }

    // MARK: - 测试夹具

    private func makeLyrics(
        _ texts: [String],
        timestamps: [TimeInterval],
        charTimings: Bool = false
    ) -> Lyrics {
        Lyrics(
            plainLyrics: texts.joined(separator: "\n"),
            syncedLyrics: texts.enumerated().map { offset, text in
                LyricsLine(
                    timestamp: timestamps[offset],
                    text: text,
                    translation: nil,
                    roman: nil,
                    charTimings: charTimings
                        ? [LyricCharTiming(start: timestamps[offset], end: timestamps[offset] + 0.2)]
                        : nil
                )
            },
            isInstrumental: false,
            source: .lrclib
        )
    }

    private func makeTrack(_ stableId: String) -> Track {
        Track(stableId: stableId, title: "手动歌词对齐测试", path: "/nonexistent/\(stableId).flac")
    }

    /// 注入 aligned 临时目录（与 LyricsManagerCacheTests 共用槽锁），返回恢复闭包。
    private func makeAlignedDir() async throws -> (root: URL, restore: () -> Void) {
        await LyricsCacheSlotGate.shared.lock()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-manual-aligned-tests-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            LyricsCacheSlotGate.shared.unlock()
            throw error
        }
        let oldAligned = AlignedLyricsStore.directoryOverride
        AlignedLyricsStore.directoryOverride = root
        return (root, {
            AlignedLyricsStore.directoryOverride = oldAligned
            try? FileManager.default.removeItem(at: root)
            LyricsCacheSlotGate.shared.unlock()
        })
    }
}
