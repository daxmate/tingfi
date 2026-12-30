//
//  LyricsDraftControllerTests.swift
//  TingFiTests
//
//  自制歌词状态机：注入假生成服务，验证成功→editing / 取消→idle /
//  失败→error（只存本地化 key）。不测 SwiftUI 视图。
//

import Foundation
import Testing

@testable import TingFi

@MainActor
struct LyricsDraftControllerTests {
    // MARK: - 夹具

    /// 假生成服务：按脚本吐进度，可选中途抛错 / 延时（取消用）。
    private actor FakeGenerationService: LyricDraftGenerating {
        private let draft: LyricGenerationService.Draft
        private let error: LyricAlignmentError?
        private let progressSteps: [Double]
        private let delayNanoseconds: UInt64
        private var capturedLocaleOverride: Locale?
        private var didCaptureLocaleOverride = false

        init(
            draft: LyricGenerationService.Draft,
            error: LyricAlignmentError? = nil,
            progressSteps: [Double] = [],
            delayNanoseconds: UInt64 = 0
        ) {
            self.draft = draft
            self.error = error
            self.progressSteps = progressSteps
            self.delayNanoseconds = delayNanoseconds
        }

        func generate(
            track: Track,
            artistName: String?,
            albumTitle: String?,
            localeOverride: Locale?,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> LyricGenerationService.Draft {
            capturedLocaleOverride = localeOverride
            didCaptureLocaleOverride = true
            for step in progressSteps { progress(step) }
            if delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            }
            if let error { throw error }
            return draft
        }

        /// 最近一次 generate 收到的 localeOverride（called 区分「未调用」与「传了 nil」）。
        func lastLocaleOverride() -> (called: Bool, locale: Locale?) {
            (didCaptureLocaleOverride, capturedLocaleOverride)
        }
    }

    private func makeDraft() -> LyricGenerationService.Draft {
        let lines = [
            GeneratedLyricLine(text: "第一句", start: 0, end: 3),
            GeneratedLyricLine(text: "第二句", start: 3.5, end: 6),
        ]
        return LyricGenerationService.Draft(
            lines: lines,
            plainText: lines.map(\.text).joined(separator: "\n"),
            lrc: "",
            localeIdentifier: "zh",
            warnings: []
        )
    }

    /// 既有歌词夹具：带时间轴 / 来源（模拟网易云手动歌词）。
    private func makeExisting() -> Lyrics {
        Lyrics(
            plainLyrics: "第一句\n第二句",
            syncedLyrics: [
                LyricsLine(timestamp: 1, text: "第一句"),
                LyricsLine(timestamp: 4, text: "第二句"),
            ],
            isInstrumental: false,
            source: .netease,
            isGenerated: false
        )
    }

    private func makeTrack() -> Track {
        Track(
            id: nil,
            stableId: "stable-lyrics-draft-controller",
            albumId: nil,
            artistId: nil,
            title: "控制器测试",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: 20_000,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "/tmp/lyrics-draft-test.mp3",
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil
        )
    }

    // MARK: - 成功

    @Test("生成成功：进入 editing，文本 = 草稿纯文本，进度收尾到 1")
    func generateSuccessEntersEditing() async {
        let draft = makeDraft()
        let service = FakeGenerationService(draft: draft, progressSteps: [0.1, 0.6, 1])
        let controller = LyricsDraftController(service: service)

        await controller.generate(track: makeTrack())

        #expect(controller.phase == .editing)
        #expect(controller.text == draft.plainText)
        #expect(controller.draft?.plainText == draft.plainText)
        #expect(controller.progress == 1)
        #expect(controller.errorMessage == nil)
        #expect(controller.isGenerating == false)
    }

    // MARK: - 识别语言透传

    @Test("控制器把 localeOverride 透传给生成服务")
    func generatePassesLocaleOverrideToService() async {
        let service = FakeGenerationService(draft: makeDraft())
        let controller = LyricsDraftController(service: service)

        await controller.generate(track: makeTrack(), localeOverride: Locale(identifier: "ja"))

        let captured = await service.lastLocaleOverride()
        #expect(captured.called)
        #expect(captured.locale?.identifier == "ja")
    }

    @Test("缺省 localeOverride 为 nil（保持自动判定）")
    func generateDefaultsToNilLocaleOverride() async {
        let service = FakeGenerationService(draft: makeDraft())
        let controller = LyricsDraftController(service: service)

        await controller.generate(track: makeTrack())

        let captured = await service.lastLocaleOverride()
        #expect(captured.called)
        #expect(captured.locale == nil)
    }

    // MARK: - 失败

    @Test("生成失败（音频读不出）：进入 error，只存本地化 key")
    func generateFailureEntersError() async {
        let service = FakeGenerationService(draft: makeDraft(), error: .audioUnreadable)
        let controller = LyricsDraftController(service: service)

        await controller.generate(track: makeTrack())

        #expect(controller.phase == .error)
        #expect(controller.errorMessage == "lyrics.align.error.audio")
        #expect(controller.isGenerating == false)
    }

    @Test("系统不支持：错误映射到对齐页既有 key（不新增同义 key）")
    func unsupportedSystemMapsToAlignmentKey() async {
        let service = FakeGenerationService(draft: makeDraft(), error: .unsupportedSystem)
        let controller = LyricsDraftController(service: service)

        await controller.generate(track: makeTrack())

        #expect(controller.phase == .error)
        #expect(controller.errorMessage == "lyrics.align.error.unsupported")
    }

    // MARK: - 取消

    @Test("取消：真正取消在途 Task，归一到 idle")
    func cancelReturnsToIdle() async throws {
        let service = FakeGenerationService(
            draft: makeDraft(),
            delayNanoseconds: 400_000_000
        )
        let controller = LyricsDraftController(service: service)

        let task = Task { await controller.generate(track: makeTrack()) }
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(controller.isGenerating)

        controller.cancel()
        await task.value

        #expect(controller.phase == .idle)
        #expect(controller.isGenerating == false)
        #expect(controller.errorMessage == nil)
    }

    // MARK: - 入口切换

    @Test("手动编辑入口：清空旧草稿与错误，直接进 editing")
    func beginManualEditingClearsDraft() {
        let controller = LyricsDraftController(service: FakeGenerationService(draft: makeDraft()))

        controller.beginManualEditing()

        #expect(controller.phase == .editing)
        #expect(controller.text.isEmpty)
        #expect(controller.draft == nil)
        #expect(controller.existingLyrics == nil)
        #expect(controller.errorMessage == nil)
    }

    // MARK: - 当前歌词预填

    @Test("beginEditing(text:existing:)：进 editing，带文本与既有歌词")
    func beginEditingWithExistingEntersEditing() {
        let controller = LyricsDraftController(service: FakeGenerationService(draft: makeDraft()))
        let existing = makeExisting()

        controller.beginEditing(text: existing.plainLyrics, existing: existing)

        #expect(controller.phase == .editing)
        #expect(controller.text == existing.plainLyrics)
        #expect(controller.existingLyrics?.source == .netease)
        #expect(controller.draft == nil)
        #expect(controller.errorMessage == nil)
    }

    @Test("保存未改动的既有歌词：LyricsManager 收到的歌词保留原时间轴与来源")
    func saveUnchangedExistingKeepsTimeline() async {
        let manager = LyricsManager(manualOverridesForTesting: [:])
        let track = makeTrack()
        let existing = makeExisting()
        let controller = LyricsDraftController(service: FakeGenerationService(draft: makeDraft()))
        controller.beginEditing(text: existing.plainLyrics, existing: existing)

        let succeeded = await controller.save(using: manager, for: track)

        #expect(succeeded)
        let saved = await manager.manualLyrics(for: track)
        #expect(saved?.syncedLyrics == existing.syncedLyrics)
        #expect(saved?.source == .netease)
        #expect(saved?.isGenerated == false)
    }
}
