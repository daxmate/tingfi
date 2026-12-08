//
//  LyricsDraftBuilder.swift
//  TingFi
//
//  自制歌词草稿 → `Lyrics` 的纯逻辑（无 UI、不落库）。
//  用户改没改生成出来的文本，决定保留还是丢弃逐行时间轴：
//    · 文本与草稿逐行 trim 后一致 → 保留 B1 的逐行时间（synced）；
//    · 文本被改过 → 丢弃时间轴（plain），保存后走现有「重新对齐时间轴」入口。
//

import Foundation

/// 自制歌词草稿的落库前转换（纯函数，可单测）。
enum LyricsDraftBuilder {
    /// 把编辑后的纯文本 + 可选生成草稿转成 `Lyrics`（无既有歌词的旧入口）。
    static func build(
        editedText: String,
        draft: LyricGenerationService.Draft?
    ) -> Lyrics? {
        build(editedText: editedText, draft: draft, existing: nil)
    }

    /// 把编辑后的纯文本 + 可选生成草稿转成 `Lyrics`，并尽量保留既有歌词。
    ///
    /// - Parameters:
    ///   - editedText: 编辑区里的纯文本（用户可能改过生成结果，也可能只有手输内容）。
    ///   - draft: B1 生成的草稿；手动粘贴场景为 nil。
    ///   - existing: 打开编辑器时正在使用的歌词（自制 / 网易云 / lrclib / 内嵌）。
    /// - Returns: 可落库的歌词；文本为空时返回 nil（调用方负责报错，不落库）。
    static func build(
        editedText: String,
        draft: LyricGenerationService.Draft?,
        existing: Lyrics?
    ) -> Lyrics? {
        let text = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 文本未改：原样返回既有歌词——保留时间轴 / 逐字时间 / 翻译 / 罗马音 / 来源，
        // 避免「打开编辑器再保存」把已对齐的时间轴或搜索得到的来源抹掉。
        if let existing,
           normalizedLines(text) == normalizedLines(existing.plainLyrics) {
            return existing
        }

        if let draft,
           normalizedLines(text) == normalizedLines(draft.plainText),
           let synced = syncedLines(from: draft.lines) {
            return Lyrics(
                plainLyrics: text,
                syncedLyrics: synced,
                isInstrumental: false,
                source: .none,
                isGenerated: true
            )
        }

        return Lyrics(
            plainLyrics: text,
            syncedLyrics: [],
            isInstrumental: false,
            source: .none,
            isGenerated: true
        )
    }

    // MARK: - 比较

    /// 逐行比较口径：统一换行符（CRLF / CR → LF），每行只 trim 首尾空白。
    /// 行数或任一行内容不同即视为「用户改过」。
    static func normalizedLines(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - 时间轴

    /// 草稿行 → 同步歌词行；时间戳必须严格递增，否则整条时间轴作废（返回 nil）。
    /// 防御 B1 之外的输入（手工构造 / 未来切行器改动），不让非单调时间进库。
    static func syncedLines(from lines: [GeneratedLyricLine]) -> [LyricsLine]? {
        guard !lines.isEmpty else { return nil }
        var previous = -Double.infinity
        var result: [LyricsLine] = []
        result.reserveCapacity(lines.count)
        for line in lines {
            guard line.start.isFinite, line.start >= 0, line.start > previous else {
                return nil
            }
            result.append(
                LyricsLine(
                    timestamp: line.start,
                    text: line.text,
                    translation: nil,
                    roman: nil
                )
            )
            previous = line.start
        }
        return result
    }
}
