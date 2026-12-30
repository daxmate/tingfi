//
//  LyricGenerationServiceTests.swift
//  TingFiTests
//
//  自制歌词编排：假引擎注入（复用 LyricAlignmentServiceTests 的 FakeLyricsSpeechEngine），
//  覆盖正常生成、空 token、取消、语言判定与回落、质量告警、音频缺失。
//

import Foundation
import Testing

@testable import TingFi
struct LyricGenerationServiceTests {
    // MARK: - 夹具

    private struct Fixture {
        let directory: URL
        let track: Track

        init(title: String) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lyric-generate-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let audioURL = directory.appendingPathComponent("audio.mp3")
            try Data().write(to: audioURL)
            track = Track(
                id: nil,
                stableId: "lyric-generate-test",
                albumId: nil,
                artistId: nil,
                title: title,
                genre: nil,
                trackNo: nil,
                discNo: nil,
                durationMs: 20_000,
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
                replaygainAlbumPeak: nil
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// 捕获引擎工厂收到的 locale（同步 @Sendable 工厂内线程安全写入）。
    private final class CapturedLocale: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Locale?

        func set(_ locale: Locale?) {
            lock.lock()
            value = locale
            lock.unlock()
        }

        func get() -> Locale? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private func makeService(
        tokens: [AsrToken] = [],
        failure: LyricAlignmentError? = nil,
        throwsCancellation: Bool = false
    ) -> LyricGenerationService {
        let engine = FakeLyricsSpeechEngine(
            tokens: tokens,
            failure: failure,
            throwsCancellation: throwsCancellation
        )
        return LyricGenerationService(engineFactory: { _ in engine })
    }

    // MARK: - 用例

    @Test("正常生成：切行、plainText、LRC 与语言判定一致")
    func generatesDraft() async throws {
        let fixture = try Fixture(title: "晴天")
        defer { fixture.cleanup() }
        let tokens = [
            AsrToken(text: "春天的风轻轻吹过", start: 0, end: 2),
            AsrToken(text: "夏天的雨落在窗前", start: 3, end: 5),
            AsrToken(text: "秋天的叶铺满小路", start: 6, end: 8),
        ]
        let service = makeService(tokens: tokens)

        let draft = try await service.generate(track: fixture.track)

        #expect(draft.lines.count == 3)
        #expect(draft.localeIdentifier == "zh")
        #expect(draft.plainText == "春天的风轻轻吹过\n夏天的雨落在窗前\n秋天的叶铺满小路")
        #expect(draft.lrc.hasPrefix("[00:00.00] 春天的风轻轻吹过\n[00:03.00] 夏天的雨落在窗前"))
        #expect(draft.warnings.isEmpty)
    }

    @Test("空 token → alignmentFailed")
    func emptyTokensThrowAlignmentFailed() async throws {
        let fixture = try Fixture(title: "晴天")
        defer { fixture.cleanup() }
        let service = makeService(tokens: [])

        await #expect(throws: LyricAlignmentError.alignmentFailed) {
            _ = try await service.generate(track: fixture.track)
        }
    }

    @Test("引擎抛 CancellationError → cancelled（不原样漏出）")
    func cancellationMapsToCancelled() async throws {
        let fixture = try Fixture(title: "晴天")
        defer { fixture.cleanup() }
        let service = makeService(throwsCancellation: true)

        await #expect(throws: LyricAlignmentError.cancelled) {
            _ = try await service.generate(track: fixture.track)
        }
    }

    @Test("音频文件不存在 → audioUnreadable")
    func missingAudioThrowsAudioUnreadable() async throws {
        let fixture = try Fixture(title: "晴天")
        defer { fixture.cleanup() }
        var track = fixture.track
        track.path = "/nonexistent/" + UUID().uuidString + ".mp3"
        let service = makeService(tokens: [AsrToken(text: "hello", start: 0, end: 1)])

        await #expect(throws: LyricAlignmentError.audioUnreadable) {
            _ = try await service.generate(track: track)
        }
    }

    @Test("识别结果过少时写入 warnings，但不阻断")
    func sparseTranscriptAddsWarnings() async throws {
        let fixture = try Fixture(title: "晴天")
        defer { fixture.cleanup() }
        let service = makeService(tokens: [AsrToken(text: "Hi", start: 0, end: 1)])

        let draft = try await service.generate(track: fixture.track)

        #expect(draft.lines.count == 1)
        #expect(draft.warnings.count >= 2)
        #expect(draft.warnings.contains { $0.contains("1 行") })
        #expect(draft.warnings.contains { $0.contains("2 个有效字符") })
    }

    @Test("艺人名参与语言判定（标题无文字时仍能认出中文）")
    func artistHintDrivesLanguageDetection() async throws {
        let fixture = try Fixture(title: "123")
        defer { fixture.cleanup() }
        let service = makeService(tokens: [AsrToken(text: "你好世界", start: 0, end: 1)])

        let draft = try await service.generate(track: fixture.track, artistName: "周杰伦")

        #expect(draft.localeIdentifier == "zh")
    }

    @Test("标题/艺人/专辑都判不出语言时回落系统语言")
    func fallsBackToSystemLanguage() async throws {
        let fixture = try Fixture(title: "123")
        defer { fixture.cleanup() }
        let service = makeService(tokens: [AsrToken(text: "hello world", start: 0, end: 1)])

        let draft = try await service.generate(track: fixture.track)

        let expectedCode = Locale.current.language.languageCode?.identifier ?? "en"
        #expect(Locale(identifier: draft.localeIdentifier).language.languageCode?.identifier == expectedCode)
    }

    // MARK: - 手动识别语言

    @Test("标题纯拉丁默认判 en；手动指定 ja 时引擎与 Draft 都用 ja")
    func localeOverrideWinsOverAutomaticDetection() async throws {
        let fixture = try Fixture(title: "nhk_news_20261230_1300")
        defer { fixture.cleanup() }
        let captured = CapturedLocale()
        let engine = FakeLyricsSpeechEngine(
            tokens: [AsrToken(text: "こんにちは世界", start: 0, end: 1)],
            failure: nil,
            throwsCancellation: false
        )
        let service = LyricGenerationService(engineFactory: { locale in
            captured.set(locale)
            return engine
        })

        let automatic = try await service.generate(track: fixture.track)
        #expect(automatic.localeIdentifier == "en")
        #expect(captured.get()?.identifier == "en")

        let manual = try await service.generate(
            track: fixture.track,
            localeOverride: Locale(identifier: "ja")
        )
        #expect(manual.localeIdentifier == "ja")
        #expect(captured.get()?.identifier == "ja")
    }

    @Test("假名标题 + 手动 en：手动优先于自动判定")
    func manualLocaleOverridesKanaDetection() async throws {
        let fixture = try Fixture(title: "さくら")
        defer { fixture.cleanup() }
        let captured = CapturedLocale()
        let engine = FakeLyricsSpeechEngine(
            tokens: [AsrToken(text: "hello world", start: 0, end: 1)],
            failure: nil,
            throwsCancellation: false
        )
        let service = LyricGenerationService(engineFactory: { locale in
            captured.set(locale)
            return engine
        })

        let automatic = try await service.generate(track: fixture.track)
        #expect(automatic.localeIdentifier == "ja")

        let manual = try await service.generate(
            track: fixture.track,
            localeOverride: Locale(identifier: "en")
        )
        #expect(manual.localeIdentifier == "en")
        #expect(captured.get()?.identifier == "en")
    }

    @Test("空 identifier 的 localeOverride 回落自动判定")
    func emptyLocaleOverrideFallsBackToAutomatic() throws {
        let fixture = try Fixture(title: "晴天")
        defer { fixture.cleanup() }

        let locale = LyricGenerationService.resolvedLocale(
            for: fixture.track,
            localeOverride: Locale(identifier: "")
        )

        #expect(locale.identifier == "zh")
    }

    @Test("LyricGenerationLocaleOption 映射：auto→nil，其余→对应 Locale")
    func localeOptionMapping() {
        #expect(LyricGenerationLocaleOption.allCases == [.auto, .ja, .zh, .en, .ko])
        #expect(LyricGenerationLocaleOption.auto.localeOverride == nil)
        #expect(LyricGenerationLocaleOption.ja.localeOverride?.identifier == "ja")
        #expect(LyricGenerationLocaleOption.zh.localeOverride?.identifier == "zh")
        #expect(LyricGenerationLocaleOption.en.localeOverride?.identifier == "en")
        #expect(LyricGenerationLocaleOption.ko.localeOverride?.identifier == "ko")
    }
}
