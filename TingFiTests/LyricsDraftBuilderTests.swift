//
//  LyricsDraftBuilderTests.swift
//  TingFiTests
//
//  自制歌词草稿 → Lyrics 的纯逻辑：空文本、未改保留时间轴（严格单调）、
//  改过丢时间轴、isGenerated / source 正确。不测 SwiftUI 视图。
//

import Foundation
import Testing

@testable import TingFi

struct LyricsDraftBuilderTests {
    // MARK: - 夹具

    private func makeDraft(
        lines: [GeneratedLyricLine]? = nil
    ) -> LyricGenerationService.Draft {
        let resolved = lines ?? [
            GeneratedLyricLine(text: "第一句", start: 0, end: 3),
            GeneratedLyricLine(text: "第二句", start: 3.5, end: 6),
            GeneratedLyricLine(text: "第三句", start: 6.5, end: 9),
        ]
        return LyricGenerationService.Draft(
            lines: resolved,
            plainText: resolved.map(\.text).joined(separator: "\n"),
            lrc: "",
            localeIdentifier: "zh",
            warnings: []
        )
    }

    // MARK: - 空文本

    @Test("空文本 / 纯空白：返回 nil（调用方报错，不落库）")
    func emptyTextReturnsNil() {
        #expect(LyricsDraftBuilder.build(editedText: "", draft: makeDraft()) == nil)
        #expect(LyricsDraftBuilder.build(editedText: "  \n\n\t ", draft: nil) == nil)
    }

    // MARK: - 未改：保留时间轴

    @Test("文本未改：保留逐行时间轴，时间戳严格递增")
    func unchangedKeepsTimeline() throws {
        let draft = makeDraft()
        let lyrics = try #require(
            LyricsDraftBuilder.build(editedText: draft.plainText, draft: draft)
        )

        #expect(lyrics.syncedLyrics.count == 3)
        let timestamps = lyrics.syncedLyrics.compactMap(\.timestamp)
        #expect(timestamps == [0, 3.5, 6.5])
        for index in 1 ..< timestamps.count {
            #expect(timestamps[index] > timestamps[index - 1])
        }
        #expect(lyrics.syncedLyrics.map(\.text) == ["第一句", "第二句", "第三句"])
        #expect(lyrics.plainLyrics == draft.plainText)
        #expect(lyrics.isGenerated == true)
        #expect(lyrics.source == .none)
        #expect(lyrics.isInstrumental == false)
    }

    @Test("行首尾空白差异不算改动（逐行 trim 后比较），仍保留时间轴")
    func whitespaceOnlyDifferencesKeepTimeline() throws {
        let draft = makeDraft()
        let edited = "  第一句  \n第二句\n  第三句"
        let lyrics = try #require(
            LyricsDraftBuilder.build(editedText: edited, draft: draft)
        )

        #expect(lyrics.syncedLyrics.count == 3)
        #expect(lyrics.plainLyrics == edited.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - 改过：丢时间轴

    @Test("文本被改过：丢弃时间轴（synced 为空），plainLyrics = 编辑后的文本")
    func editedTextDropsTimeline() throws {
        let draft = makeDraft()
        let edited = "第一句（改）\n第二句\n第三句"
        let lyrics = try #require(
            LyricsDraftBuilder.build(editedText: edited, draft: draft)
        )

        #expect(lyrics.syncedLyrics.isEmpty)
        #expect(lyrics.plainLyrics == edited)
        #expect(lyrics.isGenerated == true)
        #expect(lyrics.source == .none)
    }

    @Test("行数变化（用户增删行）：丢弃时间轴")
    func lineCountChangeDropsTimeline() throws {
        let draft = makeDraft()
        let lyrics = try #require(
            LyricsDraftBuilder.build(
                editedText: draft.plainText + "\n第四句",
                draft: draft
            )
        )

        #expect(lyrics.syncedLyrics.isEmpty)
    }

    // MARK: - 无草稿（手动粘贴）

    @Test("手动粘贴（无草稿）：纯文本歌词 + 自制标记")
    func manualTextWithoutDraft() throws {
        let lyrics = try #require(
            LyricsDraftBuilder.build(editedText: "手写第一句\n手写第二句", draft: nil)
        )

        #expect(lyrics.syncedLyrics.isEmpty)
        #expect(lyrics.plainLyrics == "手写第一句\n手写第二句")
        #expect(lyrics.isGenerated == true)
        #expect(lyrics.source == .none)
    }

    // MARK: - 防御非单调时间

    @Test("草稿时间非严格递增：整条时间轴作废（不把坏数据写进库）")
    func nonMonotonicTimelineIsDropped() throws {
        let draft = makeDraft(
            lines: [
                GeneratedLyricLine(text: "第一句", start: 5, end: 7),
                GeneratedLyricLine(text: "第二句", start: 5, end: 8),
            ]
        )
        let lyrics = try #require(
            LyricsDraftBuilder.build(editedText: draft.plainText, draft: draft)
        )

        #expect(lyrics.syncedLyrics.isEmpty)
        #expect(lyrics.plainLyrics == draft.plainText)
    }
}
