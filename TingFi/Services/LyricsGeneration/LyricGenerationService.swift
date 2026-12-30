//
//  LyricGenerationService.swift
//  TingFi
//
//  自制歌词生成编排（无 UI、不落库）：认语言 → 复用现有 ASR 引擎转写 → 切行 → 返回草稿。
//  保存由调用方（UI 层）用 LyricsManager.setManualLyrics(_:for:) 完成。
//

import Foundation

/// 自制歌词入口页的可选识别语言（自动 / 手动语言）。
/// UI 与测试共用的唯一选项表：映射到 `Locale?`（`.auto` → nil，回落自动判定）。
enum LyricGenerationLocaleOption: String, CaseIterable, Sendable {
    case auto
    case ja
    case zh
    case en
    case ko

    /// 传给生成服务的语言覆盖；`.auto` 为 nil（走既有自动判定）。
    var localeOverride: Locale? {
        switch self {
        case .auto: return nil
        case .ja, .zh, .en, .ko: return Locale(identifier: rawValue)
        }
    }

    /// 选择器显示标题：自动走本地化键，其余用各语言原生名称（不随界面语言变化）。
    var title: String {
        switch self {
        case .auto: return "lyrics.generate.language.auto".localized
        case .ja: return "日本語"
        case .zh: return "中文"
        case .en: return "English"
        case .ko: return "한국어"
        }
    }
}

/// 无参考文本的歌词生成服务。
///
/// 与对齐服务的分工：对齐是「已有歌词文本 + 音频 → 时间轴」；
/// 自制是「只有音频 → ASR 文本 + 时间轴」。引擎、语言判定、错误类型全部复用既有实现。
struct LyricGenerationService: Sendable {
    /// 引擎工厂：按识别语言创建引擎（真机 = AppleSpeechLyricsEngine；测试 = 假引擎）。
    /// 保留 `throws`：生产工厂在 iOS/macOS 26 以下抛 unsupportedSystem（与 LyricAlignmentService 同一入口）。
    typealias EngineFactory = @Sendable (Locale) throws -> any LyricsSpeechEngine

    /// 生成草稿：不写库，交给 UI 让用户确认/编辑后再保存。
    struct Draft: Equatable, Sendable {
        let lines: [GeneratedLyricLine]
        let plainText: String
        let lrc: String
        let localeIdentifier: String
        let warnings: [String]
    }

    static let shared = LyricGenerationService()

    private let engineFactory: EngineFactory

    /// 注入引擎工厂（测试用假引擎）。
    init(engineFactory: @escaping EngineFactory) {
        self.engineFactory = engineFactory
    }

    /// 生产实例：与歌词对齐共用同一个默认引擎工厂。
    init() {
        self.engineFactory = { locale in
            try LyricAlignmentService.makeDefaultEngine(for: locale)
        }
    }

    // MARK: - 入口

    /// 生成歌词草稿。
    /// - Parameters:
    ///   - track: 曲目（只用到 title / path / durationMs）。
    ///   - artistName: 艺人显示名（Track 只有 artistId，UI 侧已知显示名时传入，用于语言判定）。
    ///   - albumTitle: 专辑名（同上）。
    ///   - localeOverride: 手动指定的识别语言；nil 走标题/艺人/专辑自动判定。
    func generate(
        track: Track,
        artistName: String? = nil,
        albumTitle: String? = nil,
        localeOverride: Locale? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Draft {
        do {
            return try await run(
                track: track,
                artistName: artistName,
                albumTitle: albumTitle,
                localeOverride: localeOverride,
                progress: progress
            )
        } catch is CancellationError {
            throw LyricAlignmentError.cancelled
        }
    }

    private func run(
        track: Track,
        artistName: String?,
        albumTitle: String?,
        localeOverride: Locale?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Draft {
        // track.path 是存储形态（相对 Documents/Music 或绝对路径），存在性判断必须经 LibraryRoot 解析。
        guard !track.path.isEmpty,
              FileManager.default.fileExists(atPath: LibraryRoot.absolutePath(forStoredPath: track.path)) else {
            throw LyricAlignmentError.audioUnreadable
        }

        let locale = Self.resolvedLocale(
            for: track,
            artistName: artistName,
            albumTitle: albumTitle,
            localeOverride: localeOverride
        )
        progress(0.05)
        let engine = try engineFactory(locale)

        let tokens: [AsrToken]
        do {
            tokens = try await engine.transcribe(
                fileURL: LibraryRoot.absoluteURL(forStoredPath: track.path),
                locale: locale,
                // 自制歌词只是取文本，不分轨窗口；CUE 曲目行为保持不变。
                audioRange: nil
            ) { value in
                // 转写阶段占用 0.05…0.85。
                progress(0.05 + min(max(value, 0), 1) * 0.80)
            }
        } catch is CancellationError {
            throw LyricAlignmentError.cancelled
        }

        try Task.checkCancellation()
        progress(0.85)

        guard !tokens.isEmpty else { throw LyricAlignmentError.alignmentFailed }
        let lines = LyricGenerationSplitter.split(tokens: tokens)
        guard !lines.isEmpty else { throw LyricAlignmentError.alignmentFailed }
        progress(1)

        let warnings = Self.qualityWarnings(for: lines)
        AppLog.info(
            .general,
            "🎤 自制歌词 locale=\(locale.identifier) tokens=\(tokens.count) lines=\(lines.count) warnings=\(warnings.count)"
        )

        return Draft(
            lines: lines,
            plainText: LyricGenerationSplitter.plainText(from: lines),
            lrc: LyricGenerationSplitter.lrc(from: lines),
            localeIdentifier: locale.identifier,
            warnings: warnings
        )
    }

    // MARK: - 语言判定

    /// 手动指定的识别语言优先（trim 后 identifier 非空才用，空则回落自动判定）；
    /// 无覆盖时用「标题 + 艺人 + 专辑」喂同一个书写系统判定函数；判不出/不可用时回落系统语言。
    static func resolvedLocale(
        for track: Track,
        artistName: String? = nil,
        albumTitle: String? = nil,
        localeOverride: Locale? = nil
    ) -> Locale {
        if let localeOverride {
            let identifier = localeOverride.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if !identifier.isEmpty {
                return Locale(identifier: identifier)
            }
        }

        let text = [track.title, artistName, albumTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let systemCode = Locale.current.language.languageCode?.identifier
        let detected = LyricAlignmentLanguageDetector.detectLanguageCode(
            in: text,
            systemLanguageCode: systemCode
        )
        let trimmed = detected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Locale.current }
        let locale = Locale(identifier: trimmed)
        guard locale.language.languageCode?.identifier.isEmpty == false else {
            return Locale.current
        }
        return locale
    }

    // MARK: - 质量启发式

    /// 没有参考文本，无法算覆盖率；用行数/字符数/最长行三项粗判，只告警不阻断。
    static func qualityWarnings(for lines: [GeneratedLyricLine]) -> [String] {
        var warnings: [String] = []
        if lines.count < 3 {
            warnings.append("生成歌词仅 \(lines.count) 行，识别质量可能不足，请人工确认")
        }
        let characterCount = lines.reduce(0) { total, line in
            total + LyricGenerationSplitter.effectiveCharacterCount(in: line.text)
        }
        if characterCount < 20 {
            warnings.append("生成歌词仅 \(characterCount) 个有效字符，识别质量可能不足，请人工确认")
        }
        let longest = lines.map { LyricGenerationSplitter.effectiveCharacterCount(in: $0.text) }.max() ?? 0
        if longest > 60 {
            warnings.append("有一行 \(longest) 个字符，可能把多句合并成一行，请人工确认")
        }
        return warnings
    }
}
