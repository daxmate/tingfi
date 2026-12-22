//
//  LyricAlignmentServiceTests.swift
//  TingFiTests
//
//  编排层：注入假引擎 + 临时目录 store，验证落库/报告/取消路径，以及语言判定纯函数。
//

import Foundation
import Testing

@testable import TingFi

// MARK: - 假引擎（共享 helper：LyricAlignmentServiceTests / LyricGenerationServiceTests 共用）

struct FakeLyricsSpeechEngine: LyricsSpeechEngine {
    let tokens: [AsrToken]
    let failure: LyricAlignmentError?
    let throwsCancellation: Bool

    init(
        tokens: [AsrToken] = [],
        failure: LyricAlignmentError? = nil,
        throwsCancellation: Bool = false
    ) {
        self.tokens = tokens
        self.failure = failure
        self.throwsCancellation = throwsCancellation
    }

    func transcribe(
        fileURL: URL,
        locale: Locale,
        audioRange: LyricAlignmentAudioRange?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [AsrToken] {
        progress(1)
        if throwsCancellation {
            throw CancellationError()
        }
        if let failure {
            throw failure
        }
        return tokens
    }
}

struct LyricAlignmentServiceTests {
    // MARK: - 夹具

    private struct Fixture {
        let directory: URL
        let audioURL: URL
        let store: AlignedLyricsStore
        let track: Track

        init(
            stableId: String = "lyrics-align-test",
            durationMs: Int = 20_000,
            startOffset: Double? = nil,
            endOffset: Double? = nil
        ) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lyrics-align-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            audioURL = directory.appendingPathComponent("audio.mp3")
            try Data().write(to: audioURL)
            store = AlignedLyricsStore(directory: directory.appendingPathComponent("aligned", isDirectory: true))
            track = Track(
                id: nil,
                stableId: stableId,
                albumId: nil,
                artistId: nil,
                title: "对齐测试",
                genre: nil,
                trackNo: nil,
                discNo: nil,
                durationMs: durationMs,
                sampleRate: nil,
                bitDepth: nil,
                channels: nil,
                path: audioURL.path,
                fileSize: nil,
                modificationDate: nil,
                contentHash: nil,
                replaygainTrackGain: nil,
                replaygainAlbumGain: nil,
                replaygainTrackPeak: nil,
                replaygainAlbumPeak: nil,
                cueSourcePath: startOffset == nil ? nil : "album.cue",
                cueTrackNo: startOffset == nil ? nil : 1,
                startOffset: startOffset,
                endOffset: endOffset
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct FixtureStore: AlignedLyricsWriting {
        let store: AlignedLyricsStore
        func write(_ lyrics: Lyrics, forStableId stableId: String) throws {
            try store.write(lyrics, forStableId: stableId)
        }
    }

    private func makeService(
        fixture: Fixture,
        tokens: [AsrToken] = [],
        failure: LyricAlignmentError? = nil,
        throwsCancellation: Bool = false
    ) -> LyricAlignmentService {
        let engine = FakeLyricsSpeechEngine(
            tokens: tokens,
            failure: failure,
            throwsCancellation: throwsCancellation
        )
        return LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store)
        )
    }

    private func plainLyrics(_ text: String) -> Lyrics {
        Lyrics(plainLyrics: text, syncedLyrics: [], isInstrumental: false, source: .lrclib)
    }

    // MARK: - 用例

    @Test("对齐结果写进 aligned 库、可读回，时间戳来自 ASR")
    func writesAlignedLyrics() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句", start: 0, end: 1.5),
                AsrToken(text: "第二句", start: 1.5, end: 3),
                AsrToken(text: "第三句", start: 3, end: 4.5),
                AsrToken(text: "第四句", start: 4.5, end: 6),
            ]
        )
        let lyrics = plainLyrics("第一句\n第二句\n第三句\n第四句")

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.lineCount == 4)
        #expect(report.matchedCount == 4)
        #expect(report.didWrite)
        #expect(report.localeIdentifier == "zh")

        let stored = try fixture.store.read(forStableId: fixture.track.stableId)
        let aligned = try #require(stored)
        #expect(aligned.syncedLyrics.count == 4)
        #expect(abs((aligned.syncedLyrics[0].timestamp ?? -1) - 0) < 0.02)
        #expect(abs((aligned.syncedLyrics[1].timestamp ?? -1) - 1.5) < 0.02)
        #expect(aligned.syncedLyrics.map(\.text) == ["第一句", "第二句", "第三句", "第四句"])
        // 时间戳全部来自识别结果，且随行号单调递增。
        let timestamps = aligned.syncedLyrics.map(\.timestamp)
        #expect(timestamps.allSatisfy { $0 != nil })
        #expect(zip(timestamps, timestamps.dropFirst()).allSatisfy { ($0 ?? -1) < ($1 ?? -1) })
        // 原文不动，只补 syncedLyrics。
        #expect(aligned.plainLyrics == lyrics.plainLyrics)
    }

    @Test("已有 synced 歌词：文本/翻译/罗马音原样保留，只换时间")
    func preservesLineMetadata() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "ありがとう", start: 1, end: 3),
                AsrToken(text: "さようなら", start: 3, end: 5),
                AsrToken(text: "おやすみ", start: 5, end: 7),
            ]
        )
        let lyrics = Lyrics(
            plainLyrics: "",
            syncedLyrics: [
                LyricsLine(timestamp: 0.5, text: "ありがとう", translation: "谢谢", roman: "arigatou"),
                LyricsLine(timestamp: 2.5, text: "さようなら", translation: nil, roman: "sayounara"),
                LyricsLine(timestamp: 4.5, text: "おやすみ", translation: nil, roman: nil),
            ],
            isInstrumental: false,
            source: .netease
        )

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.matchedCount == 3)
        #expect(report.localeIdentifier == "ja")
        let stored = try #require(try fixture.store.read(forStableId: fixture.track.stableId))
        #expect(stored.syncedLyrics.count == 3)
        #expect(abs((stored.syncedLyrics[0].timestamp ?? -1) - 1) < 0.02)
        #expect(stored.syncedLyrics[0].text == "ありがとう")
        #expect(stored.syncedLyrics[0].translation == "谢谢")
        #expect(stored.syncedLyrics[0].roman == "arigatou")
        #expect(stored.source == .netease)
    }

    @Test("引擎取消 → 抛 cancelled，且不写库")
    func cancellationPropagates() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(fixture: fixture, throwsCancellation: true)

        await #expect(throws: LyricAlignmentError.cancelled) {
            _ = try await service.align(
                track: fixture.track,
                currentLyrics: plainLyrics("第一句")
            )
        }
        let storedAfterCancel: Lyrics? = try? fixture.store.read(forStableId: fixture.track.stableId)
        #expect(storedAfterCancel == nil)
    }

    @Test("没有歌词行 → 抛 lyricsEmpty")
    func emptyLyrics() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(fixture: fixture, tokens: [AsrToken(text: "x", start: 0, end: 1)])
        let lyrics = Lyrics(plainLyrics: "\n  \n", syncedLyrics: [], isInstrumental: true, source: .none)

        await #expect(throws: LyricAlignmentError.lyricsEmpty) {
            _ = try await service.align(track: fixture.track, currentLyrics: lyrics)
        }
    }

    @Test("按书写系统判定识别语言（纯函数）")
    func detectsLanguage() {
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "君の名は", systemLanguageCode: "en") == "ja")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "사랑해", systemLanguageCode: "en") == "ko")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "月亮代表我的心", systemLanguageCode: "en") == "zh")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "hello world", systemLanguageCode: "zh") == "en")
        #expect(LyricAlignmentLanguageDetector.detectLanguageCode(in: "♪♪", systemLanguageCode: "fr") == "fr")
    }

    // MARK: - P0-1 过滤非歌词行

    @Test("过滤空行/credits：不参与对齐与覆盖率，原时间戳保留且索引不错位")
    func filtersNonLyricLinesAndKeepsIndexes() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句歌词", start: 10, end: 12),
                AsrToken(text: "第二句歌词", start: 12, end: 14),
                AsrToken(text: "第三句歌词", start: 14, end: 16),
            ]
        )
        let lyrics = Lyrics(
            plainLyrics: "",
            syncedLyrics: [
                LyricsLine(timestamp: 0.5, text: "作词: 张三", translation: nil, roman: nil),
                LyricsLine(timestamp: 0.8, text: "   ", translation: nil, roman: nil),
                LyricsLine(timestamp: 10, text: "第一句歌词", translation: nil, roman: nil),
                LyricsLine(timestamp: 12, text: "第二句歌词", translation: nil, roman: nil),
                LyricsLine(timestamp: 14, text: "第三句歌词", translation: nil, roman: nil),
            ],
            isInstrumental: false,
            source: .netease
        )

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.didWrite)
        #expect(report.lineCount == 3)
        let stored = try #require(try fixture.store.read(forStableId: fixture.track.stableId))
        #expect(stored.syncedLyrics.count == 5)
        // 被过滤行不参与对齐，但文本与时间戳原样保留。
        #expect(stored.syncedLyrics[0].text == "作词: 张三")
        #expect(stored.syncedLyrics[0].timestamp == 0.5)
        #expect(stored.syncedLyrics[1].timestamp == 0.8)
        // 正文行按原下标写回，不错位。
        #expect(abs((stored.syncedLyrics[2].timestamp ?? -1) - 10) < 0.05)
        #expect(abs((stored.syncedLyrics[3].timestamp ?? -1) - 12) < 0.05)
        #expect(abs((stored.syncedLyrics[4].timestamp ?? -1) - 14) < 0.05)
        #expect(stored.alignedSourceTextHash == LyricAlignmentService.sourceTextHash(of: lyrics))
    }

    // MARK: - P0-2 质量门

    @Test("质量门：coverage 0.5 不写库，didWrite=false 且有告警")
    func qualityGateRejectsLowCoverage() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "甲乙丙丁戊己庚辛壬癸", start: 0, end: 2),
                AsrToken(text: "子丑寅卯辰巳午未申酉", start: 2, end: 4),
                AsrToken(text: "天地玄黄宇宙洪荒日月", start: 4, end: 6),
            ]
        )
        let lyrics = syncedLyrics([
            "甲乙丙丁戊己庚辛壬癸",
            "子丑寅卯辰巳午未申酉",
            "天地玄黄宇宙洪荒日月",
            "金木水火土风雨雷电冰",
            "春夏秋冬东南西北中上",
            "江河湖海山石田土草木",
        ])

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(!report.didWrite)
        #expect(abs(report.coverage - 0.5) < 0.0001)
        #expect(report.warnings.contains { $0.contains("质量门") })
        #expect(try fixture.store.read(forStableId: fixture.track.stableId) == nil)
    }

    @Test("质量门：命中行不足（<3）即使覆盖率 100% 也不写库")
    func qualityGateRejectsTooFewAnchors() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句歌词", start: 0, end: 2),
                AsrToken(text: "第二句歌词", start: 2, end: 4),
            ]
        )
        let lyrics = syncedLyrics(["第一句歌词", "第二句歌词"])

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(report.coverage >= 0.99)
        #expect(report.matchedCount == 2)
        #expect(!report.didWrite)
        #expect(try fixture.store.read(forStableId: fixture.track.stableId) == nil)
    }

    @Test("质量门：plain-only 覆盖率 0.5 不写库，didWrite=false")
    func qualityGateRejectsPlainOnlyLowCoverage() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "甲乙丙丁戊己庚辛壬癸", start: 0, end: 2),
                AsrToken(text: "子丑寅卯辰巳午未申酉", start: 2, end: 4),
                AsrToken(text: "天地玄黄宇宙洪荒日月", start: 4, end: 6),
            ]
        )
        let lyrics = plainLyrics([
            "甲乙丙丁戊己庚辛壬癸",
            "子丑寅卯辰巳午未申酉",
            "天地玄黄宇宙洪荒日月",
            "金木水火土风雨雷电冰",
            "春夏秋冬东南西北中上",
            "江河湖海山石田土草木",
        ].joined(separator: "\n"))

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        #expect(!report.didWrite)
        #expect(abs(report.coverage - 0.5) < 0.0001)
        #expect(try fixture.store.read(forStableId: fixture.track.stableId) == nil)
    }

    // MARK: - P0-4 源文本指纹

    @Test("aligned 绑定源文本指纹：相同沿用、不同失效、旧产物兼容")
    func alignedSourceTextHashBindsVersion() {
        let source = syncedLyrics(["第一句歌词", "第二句歌词"])
        let unchanged = syncedLyrics(["第一句歌词", "第二句歌词"])
        let changed = syncedLyrics(["完全不同的歌词", "第二句歌词"])

        let aligned = Lyrics(
            plainLyrics: source.plainLyrics,
            syncedLyrics: unchanged.syncedLyrics,
            isInstrumental: false,
            source: .netease,
            alignedSourceTextHash: LyricAlignmentService.sourceTextHash(of: source)
        )

        #expect(!LyricAlignmentService.isStaleAligned(aligned, for: source))
        #expect(LyricAlignmentService.isStaleAligned(aligned, for: changed))

        let legacy = Lyrics(
            plainLyrics: source.plainLyrics,
            syncedLyrics: unchanged.syncedLyrics,
            isInstrumental: false,
            source: .netease
        )
        #expect(legacy.alignedSourceTextHash == nil)
        // 旧产物：同文 → 仍有效；异文 → 判 stale（a280 场景）。
        #expect(!LyricAlignmentService.isStaleAligned(legacy, for: source))
        let legacyChanged = Lyrics(
            plainLyrics: changed.plainLyrics,
            syncedLyrics: changed.syncedLyrics,
            isInstrumental: false,
            source: .netease
        )
        #expect(LyricAlignmentService.isStaleAligned(legacyChanged, for: source))
    }

    private func syncedLyrics(_ texts: [String]) -> Lyrics {
        Lyrics(
            plainLyrics: texts.joined(separator: "\n"),
            syncedLyrics: texts.enumerated().map { offset, text in
                LyricsLine(timestamp: Double(offset) * 2, text: text, translation: nil, roman: nil)
            },
            isInstrumental: false,
            source: .lrclib
        )
    }

    // MARK: - 逐字时间（charTimings）

    @Test("applying：synced 路径把 charTimings 复制到对应行，未对齐行保持 nil")
    func applyingCopiesCharTimingsSynced() {
        let lyrics = syncedLyrics(["第一句", "第二句"])
        let first = [
            LyricCharTiming(start: 0.1, end: 0.3),
            LyricCharTiming(start: 0.3, end: 0.5),
        ]
        let aligned = [
            AlignedLyricLine(
                index: 0, start: 0.2, end: 1, similarity: 1,
                isInterpolated: false, charTimings: first
            ),
            AlignedLyricLine(index: 1, start: 2, end: 3, similarity: 1, isInterpolated: false),
        ]

        let updated = LyricAlignmentService.applying(aligned, to: lyrics)

        #expect(updated.syncedLyrics[0].charTimings == first)
        #expect(updated.syncedLyrics[1].charTimings == nil)
        #expect(updated.syncedLyrics[0].text == "第一句")
    }

    @Test("applying：plain 路径重建歌词行时同样复制 charTimings")
    func applyingCopiesCharTimingsPlain() {
        let lyrics = plainLyrics("第一句\n第二句")
        let second = [LyricCharTiming(start: 2.2, end: 2.4)]
        let aligned = [
            AlignedLyricLine(index: 0, start: 0, end: 1, similarity: 1, isInterpolated: false),
            AlignedLyricLine(
                index: 1, start: 2, end: 3, similarity: 1,
                isInterpolated: false, charTimings: second
            ),
        ]

        let updated = LyricAlignmentService.applying(aligned, to: lyrics)

        #expect(updated.syncedLyrics.count == 2)
        #expect(updated.syncedLyrics[0].charTimings == nil)
        #expect(updated.syncedLyrics[1].charTimings == second)
    }

    @Test("对齐落库：每行 charTimings 数量 == 该行有效字符数，且落在行内")
    func writesCharTimings() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = makeService(
            fixture: fixture,
            tokens: [
                AsrToken(text: "第一句歌词", start: 0, end: 2),
                AsrToken(text: "第二句歌词", start: 2, end: 4),
                AsrToken(text: "第三句歌词", start: 4, end: 6),
            ]
        )
        let lyrics = plainLyrics("第一句歌词\n第二句歌词\n第三句歌词")

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)
        #expect(report.didWrite)

        let stored = try #require(try fixture.store.read(forStableId: fixture.track.stableId))
        #expect(stored.syncedLyrics.count == 3)
        for (index, line) in stored.syncedLyrics.enumerated() {
            let expectedCount = LyricAlignmentTextNormalizer.normalizedCharacters(
                of: line.text,
                simplifyChinese: false
            ).count
            let timings = try #require(line.charTimings)
            #expect(timings.count == expectedCount)
            let lineStart = try #require(line.timestamp)
            let lineEnd = index + 1 < stored.syncedLyrics.count
                ? (stored.syncedLyrics[index + 1].timestamp ?? lineStart)
                : lineStart + 2
            for timing in timings {
                #expect(timing.start >= lineStart - 0.001)
                #expect(timing.end <= lineEnd + 0.001)
                #expect(timing.end - timing.start >= 0.01 - 0.0001)
            }
        }
    }

    // MARK: - CUE 分轨窗口

    @Test("CUE 分轨：只把本曲窗口送进 ASR，窗口内 token 不被 duration 夹掉并写库")
    func cueWindowLimitsAudioAndKeepsTokens() async throws {
        let fixture = try Fixture(durationMs: 207_360, startOffset: 237, endOffset: 444.36)
        defer { fixture.cleanup() }
        let probe = AudioRangeProbe()
        let engine = WindowRecordingEngine(
            tokens: [
                AsrToken(text: "第一句", start: 0, end: 1.5),
                AsrToken(text: "第二句", start: 1.5, end: 3),
                AsrToken(text: "第三句", start: 3, end: 4.5),
                AsrToken(text: "第四句", start: 4.5, end: 6),
            ],
            probe: probe
        )
        let service = LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store),
            fileDurationProvider: { _ in 675.96 }
        )

        let report = try await service.align(
            track: fixture.track,
            currentLyrics: plainLyrics("第一句\n第二句\n第三句\n第四句")
        )

        // 文件内 237–444.36，正好是本曲窗口；token 仍按窗口内 0 起算。
        #expect(await probe.range == LyricAlignmentAudioRange(start: 237, end: 444.36))
        #expect(report.didWrite)
        #expect(report.matchedCount == 4)
    }

    @Test("CUE 窗口起点越过文件末尾：按音频不可读失败，不调转写")
    func cueWindowOutsideFileFails() async throws {
        let fixture = try Fixture(startOffset: 700, endOffset: 900)
        defer { fixture.cleanup() }
        let probe = AudioRangeProbe()
        let engine = WindowRecordingEngine(tokens: [AsrToken(text: "第一句", start: 0, end: 1)], probe: probe)
        let service = LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store),
            fileDurationProvider: { _ in 675.96 }
        )

        await #expect(throws: LyricAlignmentError.audioUnreadable) {
            _ = try await service.align(
                track: fixture.track,
                currentLyrics: plainLyrics("第一句")
            )
        }
        #expect(await probe.calls == 0)
    }

    // MARK: - 覆盖率回归（2026-12-09 真机：48% / 命中 21-36）

    @Test("真机回归：13 行制作名单不计入覆盖率（0.477 → 质量门通过）")
    func creditBlockDoesNotCapCoverage() async throws {
        let fixture = try Fixture(durationMs: 237_000)
        defer { fixture.cleanup() }
        let body = [
            "我不羡慕 太阳",
            "照不亮你 过往",
            "有些黑暗 我们 都一样",
            "我太嫉妒 时光",
            "能离开的 大方",
            "不用开口 也就无需躲藏",
            "有一种悲伤",
            "是你的名字停留在我的过往",
            "陪伴我呼吸 决定我微笑模样",
            "无法遗忘",
            "是笑着与你分开 思念却背对背张望",
            "剩下倔强 剩下合照一张",
            "成为彼此的路 多向往 怎会失去方向",
            "留在我过往 无法遗忘",
            "是你义无反顾 让爱成为 我身上的光",
            "给我温暖 却不准我遗忘",
            "不想要与你分开 思念才背对背张望",
            "你是所有 你是合照一张",
        ]
        let credits = [
            "Bass：刘颖嵘",
            "和声编写／和声：Brandy田晓梅",
            "弦乐：曜爆甘音乐工作室",
            "第一小提琴：蔡曜宇／陈泱瑾／骆思云",
            "第二小提琴：朱奕宁／卢思蒨",
            "中提琴：甘威鹏／牟启东",
            "大提琴：刘涵（隐分子）／叶欲新",
            "弦乐行政：黄雨柔",
            "录音工程师：单为明／杨敏奇／刘阿洛",
            "录音助理：徐振程",
            "录音室：Lights Up Studio／玉成戏院录音室／完美声音录音室／强力录音室",
            "混音工程师：Simon Li@nOiz",
            "母带后期处理：Simon Li@nOiz",
        ]
        var lines: [LyricsLine] = []
        var tokens: [AsrToken] = []
        var time = 10.0
        for text in body {
            lines.append(LyricsLine(timestamp: time, text: text, translation: nil, roman: nil))
            tokens.append(AsrToken(text: text, start: time + 0.13, end: time + 3))
            time += 4
        }
        for (index, text) in credits.enumerated() {
            lines.append(
                LyricsLine(timestamp: 220 + Double(index), text: text, translation: nil, roman: nil)
            )
        }
        let lyrics = Lyrics(
            plainLyrics: "",
            syncedLyrics: lines,
            isInstrumental: false,
            source: .netease
        )
        let service = makeService(fixture: fixture, tokens: tokens)

        let report = try await service.align(track: fixture.track, currentLyrics: lyrics)

        // 制作名单不再进分母：18 行正文全命中，覆盖率接近 1。
        #expect(report.lineCount == body.count)
        #expect(report.matchedCount == body.count)
        #expect(report.coverage >= 0.99)
        #expect(report.didWrite)
    }

    @Test("旧快照缺 cue 窗口列：刷新器回库补齐后只分析本曲窗口")
    func staleCueTrackRefreshesWindow() async throws {
        let fresh = try Fixture(durationMs: 237_000, startOffset: 0, endOffset: 237)
        defer { fresh.cleanup() }
        var stale = fresh.track
        stale.cueSourcePath = "测试专辑.cue"
        stale.startOffset = nil
        stale.endOffset = nil
        let probe = AudioRangeProbe()
        let engine = WindowRecordingEngine(
            tokens: [
                AsrToken(text: "第一句", start: 0, end: 1),
                AsrToken(text: "第二句", start: 1, end: 2),
                AsrToken(text: "第三句", start: 2, end: 3),
            ],
            probe: probe
        )
        let service = LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fresh.store),
            fileDurationProvider: { _ in 675.96 },
            trackRefresher: { _ in fresh.track }
        )

        let report = try await service.align(
            track: stale,
            currentLyrics: plainLyrics("第一句\n第二句\n第三句")
        )

        #expect(await probe.range == LyricAlignmentAudioRange(start: 0, end: 237))
        #expect(report.didWrite)
        #expect(report.matchedCount == 3)
    }

    @Test("cue 曲目缺窗口且刷新器未补齐：整文件分析且显式告警，不中断对齐")
    func cueTrackWithoutWindowFallsBackToWholeFile() async throws {
        let fixture = try Fixture(durationMs: 237_000)
        defer { fixture.cleanup() }
        // 快照来自 cue，但窗口列缺失；刷新器原样返回（模拟库里也取不到权威行）。
        var stale = fixture.track
        stale.cueSourcePath = "album.cue"
        let probe = AudioRangeProbe()
        let engine = WindowRecordingEngine(
            tokens: [
                AsrToken(text: "第一句", start: 0, end: 1),
                AsrToken(text: "第二句", start: 1, end: 2),
                AsrToken(text: "第三句", start: 2, end: 3),
            ],
            probe: probe
        )
        let service = LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store),
            fileDurationProvider: { _ in 675.96 },
            trackRefresher: { $0 }
        )

        let report = try await service.align(
            track: stale,
            currentLyrics: plainLyrics("第一句\n第二句\n第三句")
        )

        // 没有窗口 → ASR 收到整文件（nil 范围），但流程不中断、照常写库。
        #expect(await probe.range == nil)
        #expect(report.didWrite)
        #expect(report.matchedCount == 3)
    }

    // MARK: - WebDAV 行（2026-12-22）

    private func makeWebDAVFixture(
        stableId: String,
        cacheRoot: URL,
        remote: String = "music/a.mp3"
    ) throws -> (track: Track, environment: WebDAVPlaybackEnvironment, cachedURL: URL) {
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "http://nas.local:8081/dav",
            username: "u",
            libraryRootPath: "music"
        )
        let baseURL = try #require(try? WebDAVPath.normalizeBaseURL(server.serverURL))
        let cachedURL = WebDAVCacheLayout.fileURL(
            root: cacheRoot,
            baseURL: baseURL,
            remotePath: remote
        )
        var track = Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: "WebDAV 对齐测试",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: 20_000,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: remote,
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            cueSourcePath: nil,
            cueTrackNo: nil,
            startOffset: nil,
            endOffset: nil
        )
        track.source = TrackSource.webdav.rawValue
        track.webdavServerId = server.id.uuidString
        track.remotePath = remote
        let environment = WebDAVPlaybackEnvironment(
            settings: WebDAVSettings(servers: [server]),
            cache: WebDAVCacheStore(rootURL: cacheRoot)
        )
        return (track, environment, cachedURL)
    }

    @Test("WebDAV 行：缓存命中走本地缓存文件，aligned 写入/读回/revert 键合法")
    func webdavCachedTrackWritesAligned() async throws {
        let stableId = "webdav:nas.local-8081:0123456789abcdef"
        let fixture = try Fixture(stableId: stableId, durationMs: 20_000)
        defer { fixture.cleanup() }
        let cacheRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-align-webdav-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let webdav = try makeWebDAVFixture(stableId: stableId, cacheRoot: cacheRoot)
        try FileManager.default.createDirectory(
            at: webdav.cachedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([1, 2, 3]).write(to: webdav.cachedURL)

        let engine = FakeLyricsSpeechEngine(tokens: [
            AsrToken(text: "第一句", start: 0, end: 1),
            AsrToken(text: "第二句", start: 1, end: 2),
            AsrToken(text: "第三句", start: 2, end: 3),
            AsrToken(text: "第四句", start: 3, end: 4),
        ])
        let service = LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store),
            fileDurationProvider: { _ in 30 },
            trackRefresher: { $0 },
            webdavEnvironment: webdav.environment
        )

        let report = try await service.align(
            track: webdav.track,
            currentLyrics: plainLyrics("第一句\n第二句\n第三句\n第四句")
        )

        #expect(report.didWrite)
        #expect(report.matchedCount == 4)
        #expect(AlignedLyricsStore.isValidStableId(stableId))
        let aligned = try #require(try fixture.store.read(forStableId: stableId))
        #expect(aligned.syncedLyrics.map(\.text) == ["第一句", "第二句", "第三句", "第四句"])
        #expect(abs((aligned.syncedLyrics[3].timestamp ?? -1) - 3) < 0.02)

        // 恢复原时间轴 = 删除 aligned 产物；webdav stableId（冒号）键合法且幂等。
        try fixture.store.delete(forStableId: stableId)
        #expect(try fixture.store.read(forStableId: stableId) == nil)
        #expect(!fixture.store.contains(forStableId: stableId))
    }

    @Test("WebDAV 行：缓存未命中 → audioUnreadable，且不触发下载")
    func webdavUncachedTrackFailsWithoutDownload() async throws {
        let stableId = "webdav:nas.local-8081:fedcba9876543210"
        let fixture = try Fixture(stableId: stableId, durationMs: 20_000)
        defer { fixture.cleanup() }
        let cacheRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-align-webdav-miss-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let webdav = try makeWebDAVFixture(stableId: stableId, cacheRoot: cacheRoot)
        let engine = FakeLyricsSpeechEngine(tokens: [])
        let service = LyricAlignmentService(
            engineFactory: { _ in engine },
            store: FixtureStore(store: fixture.store),
            fileDurationProvider: { _ in 30 },
            trackRefresher: { $0 },
            webdavEnvironment: webdav.environment
        )

        await #expect(throws: LyricAlignmentError.audioUnreadable) {
            _ = try await service.align(
                track: webdav.track,
                currentLyrics: plainLyrics("第一句\n第二句")
            )
        }
        #expect(!FileManager.default.fileExists(atPath: webdav.cachedURL.path))
    }
}

// MARK: - CUE 窗口断言 helper

/// 记录转写时收到的音频范围（actor 隔离，满足 Sendable）。
actor AudioRangeProbe {
    private(set) var range: LyricAlignmentAudioRange?
    private(set) var calls = 0

    func record(_ audioRange: LyricAlignmentAudioRange?) {
        range = audioRange
        calls += 1
    }
}

/// 记录收到的音频范围、回放固定 token 的假引擎。
struct WindowRecordingEngine: LyricsSpeechEngine {
    let tokens: [AsrToken]
    let probe: AudioRangeProbe

    func transcribe(
        fileURL: URL,
        locale: Locale,
        audioRange: LyricAlignmentAudioRange?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [AsrToken] {
        await probe.record(audioRange)
        progress(1)
        return tokens
    }
}
