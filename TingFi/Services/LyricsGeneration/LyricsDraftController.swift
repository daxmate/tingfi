//
//  LyricsDraftController.swift
//  TingFi
//
//  自制歌词的 UI 状态机 + 编排（iOS / macOS 共用，无 SwiftUI 依赖）。
//  · 生成走 B1 `LyricGenerationService`；本类型只负责进度、取消与状态语义；
//  · 保存走 `LyricsDraftBuilder` + `LyricsManager.setManualLyrics`；
//  · 失败只存枚举（本地化 key 由视图取），不在模型层拼文案。
//

import Foundation
import Observation

/// 生成服务的可测接口：controller 单测注入假实现，生产 = `LyricGenerationService`。
/// 签名与 `LyricGenerationService.generate` 一致，不改服务行为。
protocol LyricDraftGenerating: Sendable {
    func generate(
        track: Track,
        artistName: String?,
        albumTitle: String?,
        localeOverride: Locale?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LyricGenerationService.Draft
}

extension LyricGenerationService: LyricDraftGenerating {}

/// 自制歌词流程的 UI 状态机（@MainActor，Swift 6 严格并发）。
@MainActor
@Observable
final class LyricsDraftController {
    /// 阶段：入口（idle / selecting）→ 生成中 → 可编辑 → 失败。
    enum Phase: Equatable {
        case idle
        case selecting
        case generating
        case editing
        case error
    }

    /// 失败原因（只存枚举 / 本地化 key，不直接拼文案）。
    enum Failure: String, Equatable, Sendable {
        /// 编辑区文本为空（不落库）。
        case emptyText
        case unsupportedSystem
        case audioUnreadable
        case localeUnavailable
        case assetInstallFailed
        case alignmentFailed
        case generic

        /// 本地化 key；系统能力 / 音频 / 语言 / 资源 / 识别失败复用对齐页既有键。
        var localizationKey: String {
            switch self {
            case .emptyText: return "lyrics.generate.empty"
            case .unsupportedSystem: return "lyrics.align.error.unsupported"
            case .audioUnreadable: return "lyrics.align.error.audio"
            case .localeUnavailable: return "lyrics.align.error.locale"
            case .assetInstallFailed: return "lyrics.align.error.assets"
            case .alignmentFailed: return "lyrics.align.error.failed"
            case .generic: return "lyrics.generate.error"
            }
        }
    }

    /// 视图观察的状态。
    private(set) var phase: Phase = .idle
    /// 编辑区文本（视图可双向绑定）。
    var text: String = ""
    /// B1 草稿：保留它是为了「文本未改 → 保留时间轴」的比较。
    private(set) var draft: LyricGenerationService.Draft?
    /// 正在编辑的当前歌词（nil = 新建）；文本未改时原样保留其时间轴 / 来源。
    private(set) var existingLyrics: Lyrics?
    /// 生成进度 0…1。
    private(set) var progress: Double = 0
    /// 失败原因（nil = 无错）。
    private(set) var failure: Failure?

    /// 失败文案的本地化 key（视图负责 `.localized`）。
    var errorMessage: String? { failure?.localizationKey }

    var isGenerating: Bool { phase == .generating }

    private let service: any LyricDraftGenerating
    private var runTask: Task<Void, Never>?
    /// 代次：取消 / 重开都会 +1，旧任务的任何状态写入都按代次丢弃。
    private var runGeneration = 0

    init(service: any LyricDraftGenerating = LyricGenerationService.shared) {
        self.service = service
    }

    // MARK: - 动作

    /// 回到入口（两个选择：从音频生成 / 粘贴编辑）。
    func startSelecting() {
        runGeneration += 1
        runTask?.cancel()
        runTask = nil
        text = ""
        draft = nil
        existingLyrics = nil
        progress = 0
        failure = nil
        phase = .selecting
    }

    /// 直接进入手动编辑（粘贴 / 输入歌词，不生成）。
    func beginManualEditing() {
        beginEditing(text: "", existing: nil)
    }

    /// 带既有歌词直接进编辑态（宿主传入当前正在使用的歌词）。
    /// 保存时若文本未改，builder 会原样保留它的时间轴 / 来源 / 翻译等字段。
    func beginEditing(text: String, existing: Lyrics?) {
        runGeneration += 1
        runTask?.cancel()
        runTask = nil
        self.text = text
        existingLyrics = existing
        draft = nil
        progress = 0
        failure = nil
        phase = .editing
    }

    /// 从音频生成草稿：成功后自动进入编辑态（文本 = 草稿纯文本）。
    /// `localeOverride` 非 nil 时按手动选择的语言识别，nil 走自动判定。
    func generate(
        track: Track,
        artistName: String? = nil,
        albumTitle: String? = nil,
        localeOverride: Locale? = nil
    ) async {
        runTask?.cancel()
        runGeneration += 1
        let generation = runGeneration
        phase = .generating
        progress = 0
        failure = nil
        draft = nil
        existingLyrics = nil

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.service.generate(
                    track: track,
                    artistName: artistName,
                    albumTitle: albumTitle,
                    localeOverride: localeOverride
                ) { [weak self] value in
                    Task { @MainActor in
                        self?.apply(progress: value, generation: generation)
                    }
                }
                guard self.runGeneration == generation else { return }
                self.draft = result
                self.text = result.plainText
                self.progress = 1
                self.phase = .editing
            } catch {
                guard self.runGeneration == generation else { return }
                if let failure = Self.failure(for: error) {
                    self.failure = failure
                    self.phase = .error
                } else {
                    // 取消 / CancellationError：归一为取消态（回入口）。
                    self.phase = .idle
                    self.progress = 0
                }
            }
        }
        runTask = task
        await task.value
    }

    /// 取消在途生成（真正取消 Task；取消后不在编辑态残留半成品）。
    func cancel() {
        runGeneration += 1
        runTask?.cancel()
        runTask = nil
        if phase == .generating {
            phase = .idle
            progress = 0
        }
    }

    /// 保存为手动歌词（`setManualLyrics`）；文本为空时返回 false 并给错误。
    func save(using lyricsManager: LyricsManager, for track: Track) async -> Bool {
        guard let lyrics = LyricsDraftBuilder.build(
            editedText: text,
            draft: draft,
            existing: existingLyrics
        ) else {
            failure = .emptyText
            phase = .error
            return false
        }
        await lyricsManager.setManualLyrics(lyrics, for: track)
        failure = nil
        return true
    }

    // MARK: - 错误映射

    /// 错误 → 失败原因；取消类返回 nil（调用方静默回入口）。
    static func failure(for error: Error) -> Failure? {
        if error is CancellationError { return nil }
        guard let alignmentError = error as? LyricAlignmentError else {
            return .generic
        }
        switch alignmentError {
        case .cancelled:
            return nil
        case .unsupportedSystem:
            return .unsupportedSystem
        case .audioUnreadable:
            return .audioUnreadable
        case .lyricsEmpty, .alignmentFailed:
            return .alignmentFailed
        case .alignmentTooLarge:
            // 自制歌词不走 DP 网格对齐，实际不会产出；真出现时归 generic（「自制歌词失败」），
            // 不映射到 alignmentFailed（「没有匹配到任何歌词行」会误导）。
            return .generic
        case .localeUnavailable:
            return .localeUnavailable
        case .assetInstallFailed:
            return .assetInstallFailed
        }
    }

    // MARK: - 私有

    private func apply(progress value: Double, generation: Int) {
        guard runGeneration == generation, phase == .generating else { return }
        progress = min(max(value, 0), 1)
    }
}
