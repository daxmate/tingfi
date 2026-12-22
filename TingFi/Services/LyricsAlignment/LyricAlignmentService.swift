//
//  LyricAlignmentService.swift
//  TingFi
//
//  对齐编排：取歌词行 → 认语言 → ASR 转写 → 单调对齐 → 写 aligned 歌词库。
//  依赖全部注入（引擎工厂 + 写库协议），单测不需要真机/真模型。
//

import AVFoundation
import Foundation

/// aligned 歌词落库的最小协议（测试注入临时目录 store）。
protocol AlignedLyricsWriting: Sendable {
    func write(_ lyrics: Lyrics, forStableId stableId: String) throws
}

extension AlignedLyricsStore: AlignedLyricsWriting {}

/// 歌词时间轴自动对齐服务。
///
/// 落库位置 = AlignedLyricsStore（Documents/lyrics-aligned/{stableId}.json），
/// 文本/翻译/罗马音原样保留，只替换每行 timestamp。
actor LyricAlignmentService {
    /// 引擎工厂：按识别语言创建引擎（真机 = AppleSpeechLyricsEngine；测试 = 假引擎）。
    typealias EngineFactory = @Sendable (Locale) throws -> any LyricsSpeechEngine

    /// 文件真实时长（秒）：CUE 分轨要把播放窗口换算到文件时间轴（测试可注入）。
    typealias FileDurationProvider = @Sendable (URL) async -> TimeInterval

    /// 曲目刷新器：把调用方手里的 `Track` 归一到「库里的权威行」。
    /// CUE 虚拟曲目的窗口列（startOffset / endOffset）可能丢在旧快照里（测试可注入）。
    typealias TrackRefresher = @Sendable (Track) -> Track

    static let shared = LyricAlignmentService()

    /// 质量门：对齐覆盖率下限（低于此值不写 aligned，保留原时间轴）。
    static let minimumAlignmentCoverage = 0.55

    private let engineFactory: EngineFactory
    private let store: any AlignedLyricsWriting
    private let fileDurationProvider: FileDurationProvider
    private let trackRefresher: TrackRefresher
    private let webdavEnvironment: WebDAVPlaybackEnvironment

    /// 注入引擎工厂（测试用假引擎）。
    init(
        engineFactory: @escaping EngineFactory,
        store: any AlignedLyricsWriting = AlignedLyricsStore.shared,
        fileDurationProvider: @escaping FileDurationProvider = { url in
            await LyricAlignmentService.audioFileDuration(of: url)
        },
        trackRefresher: @escaping TrackRefresher = { track in
            LyricAlignmentService.refreshCueTrack(track)
        },
        webdavEnvironment: WebDAVPlaybackEnvironment = .live()
    ) {
        self.engineFactory = engineFactory
        self.store = store
        self.fileDurationProvider = fileDurationProvider
        self.trackRefresher = trackRefresher
        self.webdavEnvironment = webdavEnvironment
    }

    /// 生产实例：用系统引擎（iOS 26 / macOS 26 以下在调用时抛 unsupportedSystem）。
    ///
    /// 工厂写成显式闭包而不是直接传 makeDefaultEngine 函数值：
    /// 直接传会让编译器报「non-Sendable function value → @Sendable」（零警告纪律）。
    init(
        store: any AlignedLyricsWriting = AlignedLyricsStore.shared,
        webdavEnvironment: WebDAVPlaybackEnvironment = .live()
    ) {
        self.engineFactory = { locale in
            try LyricAlignmentService.makeDefaultEngine(for: locale)
        }
        self.store = store
        self.fileDurationProvider = { url in
            await LyricAlignmentService.audioFileDuration(of: url)
        }
        self.trackRefresher = { track in
            LyricAlignmentService.refreshCueTrack(track)
        }
        self.webdavEnvironment = webdavEnvironment
    }

    /// 读文件真实时长（秒）；读不到返回 0（有窗口时按「无可用音频」处理）。
    static func audioFileDuration(of url: URL) async -> TimeInterval {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return 0 }
        return duration.seconds
    }

    /// 生产引擎工厂：iOS 26 / macOS 26 以下直接不支持。
    static func makeDefaultEngine(for locale: Locale) throws -> any LyricsSpeechEngine {
        _ = locale
        if #available(iOS 26.0, macOS 26.0, *) {
            return AppleSpeechLyricsEngine()
        }
        throw LyricAlignmentError.unsupportedSystem
    }

    // MARK: - 入口

    @discardableResult
    func align(
        track: Track,
        currentLyrics: Lyrics,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> LyricAlignmentReport {
        do {
            return try await run(track: track, currentLyrics: currentLyrics, progress: progress)
        } catch is CancellationError {
            throw LyricAlignmentError.cancelled
        }
    }

    private func run(
        track inputTrack: Track,
        currentLyrics: Lyrics,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LyricAlignmentReport {
        // 视图 / 播放队列里可能是缺 cue 列的旧快照：先归一到库里的权威行，再算窗口。
        let track = trackRefresher(inputTrack)
        let input = Self.alignmentInput(from: currentLyrics)
        let lines = input.lines
        guard !lines.isEmpty else { throw LyricAlignmentError.lyricsEmpty }

        let lyricsText = lines.map(\.text).joined(separator: "\n")
        let languageCode = LyricAlignmentLanguageDetector.detectLanguageCode(in: lyricsText)
        let locale = Locale(identifier: languageCode)

        // 音频文件解析唯一入口：本地行经 LibraryRoot（行为不变）；WebDAV 行经
        // WebDAVTrackLocator 取本地缓存文件 URL——仅缓存命中，**不触发下载**
        // （入口已要求正在播放且已缓存；未命中按 audioUnreadable 失败）。
        guard let fileURL = WebDAVTrackLocator.existingLocalURL(
            for: track,
            environment: webdavEnvironment
        ) else {
            throw LyricAlignmentError.audioUnreadable
        }

        let audioRange = try await alignmentAudioRange(track: track, fileURL: fileURL)

        progress(0.02)
        let engine = try engineFactory(locale)
        let tokens: [AsrToken]
        do {
            tokens = try await engine.transcribe(
                fileURL: fileURL,
                locale: locale,
                audioRange: audioRange
            ) { value in
                progress(0.05 + value * 0.75)
            }
        } catch is CancellationError {
            throw LyricAlignmentError.cancelled
        }

        try Task.checkCancellation()
        progress(0.85)

        // token 时间轴与 duration 必须同一基准：都相对本曲窗口（切窗后 ASR 从 0 计起）。
        let duration = Double(track.durationMs ?? 0) / 1000
        Self.logTokenBasis(tokens: tokens, duration: duration, audioRange: audioRange)
        let outcome = try LyricAlignmentAligner.align(
            lines: lines,
            tokens: tokens,
            duration: duration,
            simplifyChinese: languageCode == "zh"
        )
        progress(0.95)

        let coverage = outcome.characterCount > 0
            ? Double(outcome.matchedCharacters) / Double(outcome.characterCount)
            : 0
        let minimumMatches = max(3, Int(ceil(0.5 * Double(lines.count))))
        let passesQualityGate = coverage >= Self.minimumAlignmentCoverage
            && outcome.matchedCount >= minimumMatches
        var warnings = outcome.warnings
        if !passesQualityGate {
            warnings.append(
                "质量门未通过（coverage \(String(format: "%.3f", coverage))，命中 \(outcome.matchedCount)/\(minimumMatches)）：未写入 aligned，保留原时间轴"
            )
        }

        if passesQualityGate {
            let remapped = outcome.lines.map { line in
                AlignedLyricLine(
                    index: input.indexMap[line.index],
                    start: line.start,
                    end: line.end,
                    similarity: line.similarity,
                    isInterpolated: line.isInterpolated,
                    charTimings: line.charTimings
                )
            }
            var alignedLyrics = Self.applying(remapped, to: currentLyrics)
            alignedLyrics.alignedSourceTextHash = Self.sourceTextHash(of: currentLyrics)
            try store.write(alignedLyrics, forStableId: track.stableId)
        }
        progress(1)
        AppLog.info(
            .general,
            "🎯 歌词对齐 locale=\(locale.identifier) lines=\(lines.count) matched=\(outcome.matchedCount) coverage=\(String(format: "%.3f", coverage)) medianOffset=\(String(format: "%.3f", outcome.medianOffset)) didWrite=\(passesQualityGate)"
        )

        return LyricAlignmentReport(
            lineCount: lines.count,
            matchedCount: outcome.matchedCount,
            matchedCharacters: outcome.matchedCharacters,
            characterCount: outcome.characterCount,
            medianOffset: outcome.medianOffset,
            localeIdentifier: locale.identifier,
            warnings: warnings,
            didWrite: passesQualityGate
        )
    }

    // MARK: - 对齐窗口

    /// CUE 虚拟曲目回库补齐窗口列。
    ///
    /// 真机 2026-12-09：日志里一条「🎯 对齐窗口」都没有 = `TrackPlaybackWindow(track:)` 拿到的是
    /// `startOffset == nil` 的 Track（播放队列 / 视图缓存的旧快照），整张专辑被当成本曲送去 ASR。
    /// 只要曲目来自 cue 而窗口缺失，就按 stableId 回库取一次权威行；取不到保留原值，
    /// 由 `alignmentAudioRange` 打出显式告警（绝不静默）。
    static func refreshCueTrack(_ track: Track) -> Track {
        guard track.startOffset == nil, track.cueSourcePath != nil else { return track }
        guard let fresh = try? DatabaseManager.shared.getTrack(byStableId: track.stableId),
              fresh.startOffset != nil
        else { return track }
        AppLog.warn(
            .general,
            "🎯 对齐曲目缺窗口（旧快照）：startOffset=nil → 回库 start="
                + seconds(fresh.startOffset ?? 0)
                + " end=" + (fresh.endOffset.map { seconds($0) } ?? "nil")
                + " stableId=" + track.stableId
        )
        return fresh
    }

    /// CUE 虚拟曲目：只分析本曲窗口；普通曲目返回 nil（整文件，行为不变）。
    private func alignmentAudioRange(
        track: Track,
        fileURL: URL
    ) async throws -> LyricAlignmentAudioRange? {
        let fileDuration = await fileDurationProvider(fileURL)
        guard let window = TrackPlaybackWindow(track: track) else {
            // 普通曲目 = 整文件；cue 曲目走到这里说明窗口列缺失（数据问题），必须出声，不能静默。
            if track.cueSourcePath != nil {
                AppLog.warn(
                    .general,
                    "🎯 对齐窗口缺失: cue 曲目 startOffset=nil（stableId=\(track.stableId)），本次按整文件分析"
                )
            } else {
                AppLog.info(.general, "🎯 对齐范围: 整文件 file=\(Self.seconds(fileDuration))")
            }
            return nil
        }
        guard let range = LyricAlignmentWindow.audioRange(for: window, fileDuration: fileDuration) else {
            AppLog.warn(
                .general,
                "🎯 对齐窗口不可用: start=\(Self.seconds(window.start)) "
                    + "end=\(window.end.map { Self.seconds($0) } ?? "nil") "
                    + "file=\(Self.seconds(fileDuration))"
            )
            throw LyricAlignmentError.audioUnreadable
        }
        AppLog.info(
            .general,
            "🎯 对齐窗口: start=\(Self.seconds(range.start)) end=\(Self.seconds(range.end)) "
                + "dur=\(Self.seconds(range.duration)) file=\(Self.seconds(fileDuration))"
        )
        return range
    }

    /// 诊断：token 时间轴必须与 align(duration:) 同基准（都相对本曲窗口）。
    /// 超窗 >1s 说明 ASR 吃的是整轨文件——只告警，夹断由 aligner 的边界负责。
    static func logTokenBasis(
        tokens: [AsrToken],
        duration: TimeInterval,
        audioRange: LyricAlignmentAudioRange?
    ) {
        guard duration > 0, let tokenEnd = tokens.map(\.end).max() else { return }
        let overflow = tokenEnd - duration
        guard overflow > 1 else { return }
        let basis = audioRange == nil ? "整文件" : "窗口"
        AppLog.warn(
            .general,
            "🎯 对齐时间基准异常: tokenEnd=\(seconds(tokenEnd)) 超出 \(seconds(overflow))s"
                + "（duration=\(seconds(duration))，范围=\(basis)）"
        )
    }

    private static func seconds(_ value: TimeInterval) -> String {
        String(format: "%.3f", value)
    }

    // MARK: - 歌词行

    /// 对齐输入：有 synced 歌词就保留原时间当先验；只有 plain 就按行切、先验为 nil。
    static func alignmentLines(from lyrics: Lyrics) -> [LyricAlignmentAligner.LineInput] {
        alignmentInput(from: lyrics).lines
    }

    /// 对齐输入 + 原下标映射：过滤空行/credits 后，filteredIndex → 原 syncedLyrics 下标。
    /// plain 路径的下标是过滤后 plain 行数组的下标（`applying` 用同一过滤规则）。
    static func alignmentInput(
        from lyrics: Lyrics
    ) -> (lines: [LyricAlignmentAligner.LineInput], indexMap: [Int]) {
        if !lyrics.syncedLyrics.isEmpty {
            var lines: [LyricAlignmentAligner.LineInput] = []
            var indexMap: [Int] = []
            for (index, line) in lyrics.syncedLyrics.enumerated()
                where !LyricAlignmentTextNormalizer.isNonLyricLine(line.text) {
                lines.append(LyricAlignmentAligner.LineInput(text: line.text, priorStart: line.timestamp))
                indexMap.append(index)
            }
            return (lines, indexMap)
        }
        let plain = plainLines(from: lyrics)
            .filter { !LyricAlignmentTextNormalizer.isNonLyricLine($0) }
        return (
            plain.map { LyricAlignmentAligner.LineInput(text: $0, priorStart: nil) },
            Array(plain.indices)
        )
    }

    /// plain 歌词切行：去首尾空行（中间空行保留，作为分隔行）。
    /// 源歌词文本指纹（参与对齐的行）：用于 aligned 产物绑定源文本版本。
    static func sourceTextHash(of lyrics: Lyrics) -> String {
        LyricAlignmentTextNormalizer.sourceTextHash(ofLines: alignmentInput(from: lyrics).lines.map(\.text))
    }

    /// aligned 产物是否已过期：源文本变化即失效。
    /// 旧产物（hash=nil）没有记录指纹，用 aligned 自身文本现算指纹再比较（同样只取可对齐行）。
    static func isStaleAligned(_ aligned: Lyrics, for currentLyrics: Lyrics) -> Bool {
        let referenceHash = aligned.alignedSourceTextHash ?? sourceTextHash(of: aligned)
        return referenceHash != sourceTextHash(of: currentLyrics)
    }

    static func plainLines(from lyrics: Lyrics) -> [String] {
        var lines = lyrics.plainLyrics
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// 把对齐时间写回 Lyrics：文本/翻译/罗马音原样保留，只换 timestamp。
    static func applying(_ aligned: [AlignedLyricLine], to lyrics: Lyrics) -> Lyrics {
        if !lyrics.syncedLyrics.isEmpty {
            var timestamps = lyrics.syncedLyrics.map(\.timestamp)
            var charTimings: [Int: [LyricCharTiming]] = [:]
            for line in aligned where timestamps.indices.contains(line.index) {
                timestamps[line.index] = line.start
                if let timings = line.charTimings { charTimings[line.index] = timings }
            }
            let updated = lyrics.syncedLyrics.enumerated().map { index, line in
                LyricsLine(
                    timestamp: timestamps[index],
                    text: line.text,
                    translation: line.translation,
                    roman: line.roman,
                    charTimings: charTimings[index]
                )
            }
            return Lyrics(
                plainLyrics: lyrics.plainLyrics,
                syncedLyrics: updated,
                isInstrumental: lyrics.isInstrumental,
                source: lyrics.source
            )
        }

        let plain = plainLines(from: lyrics)
            .filter { !LyricAlignmentTextNormalizer.isNonLyricLine($0) }
        var timestamps = [TimeInterval?](repeating: nil, count: plain.count)
        var charTimings: [Int: [LyricCharTiming]] = [:]
        for line in aligned where timestamps.indices.contains(line.index) {
            timestamps[line.index] = line.start
            if let timings = line.charTimings { charTimings[line.index] = timings }
        }
        let rebuilt = plain.enumerated().map { index, text in
            LyricsLine(
                timestamp: timestamps[index],
                text: text,
                translation: nil,
                roman: nil,
                charTimings: charTimings[index]
            )
        }
        return Lyrics(
            plainLyrics: lyrics.plainLyrics,
            syncedLyrics: rebuilt,
            isInstrumental: lyrics.isInstrumental,
            source: lyrics.source
        )
    }
}

// MARK: - 语言判定

/// 按歌词文本的书写系统判定识别语言（纯函数，可单测）。
enum LyricAlignmentLanguageDetector {
    /// 返回 ISO 639-1 语言码；判断不出来时用系统语言。
    static func detectLanguageCode(
        in text: String,
        systemLanguageCode: String? = nil
    ) -> String {
        var kana = 0
        var hangul = 0
        var han = 0
        var latin = 0

        for scalar in text.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x3040 ... 0x309F, 0x30A0 ... 0x30FF, 0x31F0 ... 0x31FF:
                kana += 1
            case 0x1100 ... 0x11FF, 0x3130 ... 0x318F, 0xAC00 ... 0xD7AF:
                hangul += 1
            case 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF:
                han += 1
            case 0x0041 ... 0x005A, 0x0061 ... 0x007A, 0x00C0 ... 0x024F:
                latin += 1
            default:
                break
            }
        }

        if kana > 0 { return "ja" }
        if hangul > 0 { return "ko" }
        if han > 0, han >= latin { return "zh" }
        if latin > 0 { return "en" }
        return systemLanguageCode
            ?? Locale.current.language.languageCode?.identifier
            ?? "en"
    }
}
