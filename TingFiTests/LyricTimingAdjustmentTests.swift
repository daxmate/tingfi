//
//  LyricTimingAdjustmentTests.swift
//  TingFiTests
//
//  T3.1 调整态纯逻辑：拖动换算 / 量化 / 夹紧 / 试听范围 / 循环判据 / 预览解算。
//
//  口径来源：任务包 §3.2（拖动）、§3.4（试听）、§4B（预览 helper）。
//  每条断言都对应一个可注入的反向改动（见任务报告的反向验证清单）。
//

import CoreGraphics
import Foundation
import Testing

@testable import TingFi

@Suite("LyricTimingAdjustment：拖动 / 试听 / 预览")
struct LyricTimingAdjustmentTests {
    // MARK: - 夹具

    private func makeLines(_ timestamps: [TimeInterval]) -> [LyricsLine] {
        timestamps.enumerated().map { index, ts in
            LyricsLine(timestamp: ts, text: "line \(index)")
        }
    }

    // MARK: - 拖动方向与步进

    @Test("方向：上拖（负位移）= 提前，下拖（正位移）= 延后")
    func dragDirection() {
        // 0.1 步进的浮点有尾巴（30pt → 0.30000000000000004），一律用容差比较
        #expect(abs(LyricTimingAdjustment.dragDelta(translationHeight: -30) + 0.3) < 0.0001)
        #expect(abs(LyricTimingAdjustment.dragDelta(translationHeight: 30) - 0.3) < 0.0001)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 0) == 0)
    }

    @Test("换算：1pt = 0.01s；量化到 0.1s；夹 ±5s")
    func dragScaleAndQuantize() {
        #expect(LyricTimingAdjustment.secondsPerPoint == 0.01)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 1) == 0)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 4) == 0)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 5) == 0.1)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: 900) == 5.0)
        #expect(LyricTimingAdjustment.dragDelta(translationHeight: -900) == -5.0)
    }

    @Test("已有偏移 + 拖动预览 → 量化后的合成值")
    func combinedValue() {
        #expect(LyricTimingAdjustment.combined(committed: 0.3, preview: 0.1) == 0.4)
        #expect(LyricTimingAdjustment.combined(committed: 0.3, preview: -0.1) == 0.2)
        #expect(LyricTimingAdjustment.combined(committed: 4.9, preview: 0.5) == 5.0)
    }

    // MARK: - 试听范围

    @Test("首行：起点夹到 0（不出现负时间）")
    func auditionRangeFirstLine() throws {
        let lines = makeLines([0.2, 3.0])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 0))
        #expect(range.start == 0)
        // end = min(next 3.0 - 0.2, 0.2 + 6) = 2.8；且 ≥ start + 1
        #expect(abs(range.end - 2.8) < 0.0001)
    }

    @Test("末行：无下一行 → line.start + 5")
    func auditionRangeLastLine() throws {
        let lines = makeLines([2.0, 10.0])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 1))
        #expect(range.start == 9.5)
        #expect(range.end == 15.0)
    }

    @Test("相邻行很密：end 让到下一行之前，且不少于 1 秒")
    func auditionRangeShortGap() throws {
        let lines = makeLines([1.0, 1.2])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 0))
        #expect(range.start == 0.5)
        // next - 0.2 = 1.0 < start + 1.0 = 1.5 → 兜底到 1.5
        #expect(abs(range.end - 1.5) < 0.0001)
    }

    @Test("长句：最多跨到 line.start + 6")
    func auditionRangeMaximumSpan() throws {
        let lines = makeLines([3.0, 60.0])
        let range = try #require(LyricTimingAdjustment.auditionRange(lines: lines, index: 0))
        #expect(range.start == 2.5)
        #expect(abs(range.end - 9.0) < 0.0001)
    }

    @Test("无时间戳 / 越界 → 不可试听")
    func auditionRangeUnavailable() {
        let lines = [LyricsLine(timestamp: nil, text: "x")]
        #expect(LyricTimingAdjustment.auditionRange(lines: lines, index: 0) == nil)
        #expect(LyricTimingAdjustment.auditionRange(lines: lines, index: 3) == nil)
        #expect(LyricTimingAdjustment.auditionRange(lines: [], index: 0) == nil)
    }

    @Test("循环判据：到 end − 0.05 才回跳")
    func shouldLoopBoundary() {
        let range = LyricAuditionRange(start: 1.0, end: 3.0)
        #expect(!LyricTimingAdjustment.shouldLoop(time: 2.8, range: range))
        #expect(!LyricTimingAdjustment.shouldLoop(time: 2.94, range: range))
        #expect(LyricTimingAdjustment.shouldLoop(time: 2.95, range: range))
        #expect(LyricTimingAdjustment.shouldLoop(time: 3.2, range: range))
    }

    // MARK: - 预览解算

    @Test("本行范围：预览只动目标行")
    func previewMovesOnlyTargetLine() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: [:],
            songOffset: 0,
            scope: .line,
            targetIndex: 1,
            previewDelta: 0.5
        )
        #expect(preview[0].timestamp == 1.0)
        #expect(abs((preview[1].timestamp ?? 0) - 3.5) < 0.0001)
        #expect(preview[2].timestamp == 5.0)
    }

    @Test("整首范围：预览平移所有行")
    func previewMovesAllLines() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: [:],
            songOffset: 0,
            scope: .song,
            targetIndex: 0,
            previewDelta: 0.4
        )
        let stamps = preview.compactMap(\.timestamp)
        #expect(stamps.count == 3)
        for (actual, expected) in zip(stamps, [1.4, 3.4, 5.4]) {
            #expect(abs(actual - expected) < 0.0001)
        }
    }

    @Test("整首范围：负方向夹紧到最早一行 = 0（预览与生效一致）")
    func previewClampsSongShift() {
        let lines = makeLines([0.3, 2.0])
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: [:],
            songOffset: 0,
            scope: .song,
            targetIndex: 0,
            previewDelta: -3.0
        )
        #expect(preview[0].timestamp == 0)
        #expect(abs((preview[1].timestamp ?? 0) - 1.7) < 0.0001)
    }

    @Test("预览叠加已提交的两层偏移（本行 / 整首都不丢）")
    func previewKeepsCommittedOffsets() {
        let lines = makeLines([1.0, 3.0, 5.0])
        let keys = LyricLineOffsetResolution.keys(for: lines)
        let committed = [keys[2].storageKey: 0.4]
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: committed,
            songOffset: -0.1,
            scope: .line,
            targetIndex: 0,
            previewDelta: 0.2
        )
        #expect(abs((preview[0].timestamp ?? 0) - 1.1) < 0.0001)
        #expect(abs((preview[1].timestamp ?? 0) - 2.9) < 0.0001)
        #expect(abs((preview[2].timestamp ?? 0) - 5.3) < 0.0001)
    }

    @Test("零预览 = 只套已提交值（松手后画面不跳）")
    func zeroPreviewEqualsCommitted() {
        let lines = makeLines([1.0, 3.0])
        let keys = LyricLineOffsetResolution.keys(for: lines)
        let committed = [keys[0].storageKey: 0.3]
        let preview = LyricTimingAdjustment.previewLines(
            lines: lines,
            lineOffsets: committed,
            songOffset: 0.2,
            scope: .line,
            targetIndex: 0,
            previewDelta: 0
        )
        let reference = LyricTimingAdjustment.adjustedLines(
            lines,
            lineOffsets: committed,
            songOffset: 0.2
        )
        #expect(preview.map(\.timestamp) == reference.map(\.timestamp))
    }

    @Test("整首提交值：夹紧基线只含逐行偏移（最早 2s、已提交 -1、再拖 -1 → -2）")
    func committedSongOffsetUsesLineOnlyBaseline() {
        // 原始最早 1s，行偏移 +1 → 行偏移后最早 2s
        let raw = makeLines([1.0, 4.0])
        let keys = LyricLineOffsetResolution.keys(for: raw)
        let lineAdjusted = LyricLineOffsetResolution.adjustedLines(
            raw,
            offsets: [keys[0].storageKey: 1.0]
        )
        #expect(abs((lineAdjusted[0].timestamp ?? 0) - 2.0) < 0.0001)

        let value = LyricTimingAdjustment.committedSongOffset(
            base: -1,
            delta: -1,
            lineAdjustedLines: lineAdjusted
        )
        #expect(abs(value + 2) < 0.0001, "2 + (-2) = 0，正好贴到最早一行")

        // 旧实现（拿已套整首偏移的行做基线）会被提前夹住：最早 1 → 只到 -1
        let songApplied = LyricSongOffsetResolution.adjustedLines(lineAdjusted, offset: -1)
        let legacy = LyricSongOffsetResolution.clamped(
            LyricSongOffsetResolution.quantize(-1 + -1),
            lines: songApplied
        )
        #expect(abs(legacy + 1) < 0.0001, "反例：错误基线把可达范围压窄 1s")

        // 再往负拖只剩 0 这条硬边界
        let beyond = LyricTimingAdjustment.committedSongOffset(
            base: value,
            delta: -1,
            lineAdjustedLines: lineAdjusted
        )
        #expect(abs(beyond + 2) < 0.0001)
    }

    @Test("整首提交值：±5s 约定范围优先（最早 20s、已提交 -3、再拖 -5 → -5）")
    func committedSongOffsetPrefersMagnitudeRange() {
        let lines = makeLines([20.0, 40.0])
        let value = LyricTimingAdjustment.committedSongOffset(
            base: -3,
            delta: -5,
            lineAdjustedLines: lines
        )
        #expect(abs(value + 5) < 0.0001, "范围优先：最早 20s 也不允许 -8")

        let positive = LyricTimingAdjustment.committedSongOffset(
            base: 4.0,
            delta: 1.0,
            lineAdjustedLines: lines
        )
        #expect(abs(positive - 5.0) < 0.0001)
    }

    @Test("整首提交值：最早行边界更严时按边界收窄（最早 0.5s、拖 -2 → -0.5）")
    func committedSongOffsetLineBoundaryWins() {
        let lines = makeLines([0.5, 3.0])
        let value = LyricTimingAdjustment.committedSongOffset(
            base: 0,
            delta: -2,
            lineAdjustedLines: lines
        )
        #expect(abs(value + 0.5) < 0.0001)
    }

    @Test("越界目标行 / 空行数组 → 原样返回（不崩）")
    func previewInvalidTargetIsIdentity() {
        let lines = makeLines([1.0, 2.0])
        for scope in LyricAdjustScope.allCases {
            let preview = LyricTimingAdjustment.previewLines(
                lines: lines,
                lineOffsets: [:],
                songOffset: 0,
                scope: scope,
                targetIndex: 9,
                previewDelta: 0.5
            )
            #expect(preview == lines)
        }
        #expect(
            LyricTimingAdjustment.previewLines(
                lines: [],
                lineOffsets: [:],
                songOffset: 0,
                scope: .song,
                targetIndex: 0,
                previewDelta: 0.5
            ).isEmpty
        )
    }

    @Test("范围枚举：本地化 key 与 case 一一对应")
    func scopeTitles() {
        #expect(LyricAdjustScope.line.titleKey == "lyrics_adjust_scope_line")
        #expect(LyricAdjustScope.song.titleKey == "lyrics_adjust_scope_song")
        #expect(LyricAdjustScope.allCases.count == 2)
    }
}

// MARK: - 手势阈值契约（2026-12-17：单击歌词行误入调整态）

/// 纯 Foundation 字符串逻辑：扫描前剥注释与字符串，fail-closed（文件缺 / 读不到 = 红）。
enum LyricTimingGestureContract {
    static let overlayPath = "TingFi/Views/Player/LyricTimingAdjustOverlay.swift"
    static let lyricsViewPath = "TingFi/Views/Player/LyricsView.swift"
    static let lyricsContentPath = "TingFi/Views/Player/LyricsView+LyricsContent.swift"

    /// 唯一阈值常量：0.5s 写死在契约里，调小 / 改回 0.35 即红
    static let thresholdDeclaration = "static let enterHoldDuration: TimeInterval = 0.5"
    /// 页面双击等待窗口常量（约 0.3s，供阈值下限比较）
    static let windowDeclaration = "static let pageDoubleTapWindow: TimeInterval = 0.3"
    static let gestureUsage = "LongPressGesture(minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)"
    static let longPressPrefix = "LongPressGesture(minimumDuration:"
    /// 旧硬编码阈值（禁）：0.35
    static let hardcodedOldDurationPattern = #"minimumDuration:\s*0?\.35\b"#
    /// 页面级双击跟唱保留（防被顺手删）
    static let doubleTapTokens: [String] = [
        ".highPriorityGesture(",
        "TapGesture(count: 2)",
        "karaoke.toggleKaraokeMode()",
    ]
    /// 行单击三态语义保留：调整态换目标行 / 跟唱点句 / 普通模式跳播
    static let singleTapTokens: [String] = [
        ".onTapGesture {",
        "adjustTargetIndex = index",
        "karaoke.clickLine(index: index)",
        "karaoke.seekToLyricLine(index)",
    ]

    /// 去掉 // 行注释、/* */ 块注释与字符串字面量（保持换行，便于定位）
    static func stripCommentsAndStrings(_ source: String) -> String {
        var result: [Character] = []
        let chars = Array(source)
        var index = 0
        var inBlock = false
        var inLine = false
        var inString = false
        while index < chars.count {
            let character = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            if inLine {
                if character == "\n" {
                    inLine = false
                    result.append(character)
                } else {
                    result.append(" ")
                }
                index += 1
                continue
            }
            if inBlock {
                if character == "*", next == "/" {
                    inBlock = false
                    result.append(" ")
                    result.append(" ")
                    index += 2
                    continue
                }
                result.append(character == "\n" ? "\n" : " ")
                index += 1
                continue
            }
            if inString {
                if character == "\\", next != nil {
                    result.append(" ")
                    result.append(" ")
                    index += 2
                    continue
                }
                if character == "\"" {
                    inString = false
                    result.append(" ")
                } else {
                    result.append(character == "\n" ? "\n" : " ")
                }
                index += 1
                continue
            }
            if character == "/", next == "/" {
                inLine = true
                result.append(" ")
                result.append(" ")
                index += 2
                continue
            }
            if character == "/", next == "*" {
                inBlock = true
                result.append(" ")
                result.append(" ")
                index += 2
                continue
            }
            if character == "\"" {
                inString = true
                result.append(" ")
                index += 1
                continue
            }
            result.append(character)
            index += 1
        }
        return String(result)
    }

    /// 守卫 1：长按阈值只在一个常量定义，手势用它；不得再出现硬编码 0.35
    static func overlayViolations(sources: [String: String]) -> [String] {
        guard let source = sources[overlayPath] else {
            return ["手势文件读不到（fail-closed）：\(overlayPath)"]
        }
        let stripped = stripCommentsAndStrings(source)
        var violations: [String] = []
        if !stripped.contains(thresholdDeclaration) {
            violations.append("\(overlayPath) 缺少唯一阈值常量：\(thresholdDeclaration)")
        }
        if !stripped.contains(windowDeclaration) {
            violations.append("\(overlayPath) 缺少双击等待窗口常量：\(windowDeclaration)")
        }
        let longPressCount = stripped.components(separatedBy: longPressPrefix).count - 1
        if longPressCount != 1 {
            violations.append("\(overlayPath) 长按手势应只有一处（实际 \(longPressCount)）")
        }
        if !stripped.contains(gestureUsage) {
            violations.append("\(overlayPath) 长按手势必须使用唯一常量：\(gestureUsage)")
        }
        if stripped.range(of: hardcodedOldDurationPattern, options: .regularExpression) != nil {
            violations.append("\(overlayPath) 仍硬编码旧的 minimumDuration: 0.35 → 必须使用 enterHoldDuration")
        }
        return violations
    }

    /// 守卫 2：页面级双击跟唱手势仍在 LyricsView
    static func doubleTapRetainedViolations(sources: [String: String]) -> [String] {
        guard let source = sources[lyricsViewPath] else {
            return ["歌词页文件读不到（fail-closed）：\(lyricsViewPath)"]
        }
        let stripped = stripCommentsAndStrings(source)
        return doubleTapTokens.filter { !stripped.contains($0) }
            .map { "\(lyricsViewPath) 缺少页面级双击跟唱手势 token：\($0)" }
    }

    /// 守卫 3：行单击三态语义仍在 LyricsView+LyricsContent
    static func singleTapRetainedViolations(sources: [String: String]) -> [String] {
        guard let source = sources[lyricsContentPath] else {
            return ["歌词正文文件读不到（fail-closed）：\(lyricsContentPath)"]
        }
        let stripped = stripCommentsAndStrings(source)
        return singleTapTokens.filter { !stripped.contains($0) }
            .map { "\(lyricsContentPath) 缺少行单击语义 token：\($0)" }
    }
}

private enum LyricTimingGestureFixture {
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    enum FixtureError: Error {
        case unreadable(String)
    }

    static let guardedPaths = [
        LyricTimingGestureContract.overlayPath,
        LyricTimingGestureContract.lyricsViewPath,
        LyricTimingGestureContract.lyricsContentPath,
    ]

    /// 读取三个受护文件（相对仓库根）；任一读不到即抛错（fail-closed）
    static func loadSources() throws -> [String: String] {
        var sources: [String: String] = [:]
        for path in guardedPaths {
            let url = repositoryRoot.appendingPathComponent(path)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw FixtureError.unreadable(path)
            }
            sources[path] = text
        }
        return sources
    }
}

// MARK: - 真实源码守卫

struct LyricTimingGestureContractTests {
    @Test("阈值：长按 0.5s，严格大于双击等待窗口与旧值 0.35s")
    func thresholdKeepsMargin() {
        #expect(LyricTimingAdjustGesture.enterHoldDuration == 0.5)
        #expect(LyricTimingAdjustGesture.pageDoubleTapWindow == 0.3)
        #expect(LyricTimingAdjustGesture.enterHoldDuration > LyricTimingAdjustGesture.pageDoubleTapWindow)
        #expect(LyricTimingAdjustGesture.enterHoldDuration > 0.35)
    }

    @Test("守卫 1：长按手势使用唯一阈值常量，无硬编码 0.35")
    func overlayUsesSingleConstant() throws {
        let sources = try LyricTimingGestureFixture.loadSources()
        let violations = LyricTimingGestureContract.overlayViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 2：页面级双击跟唱手势仍在")
    func pageDoubleTapRetained() throws {
        let sources = try LyricTimingGestureFixture.loadSources()
        let violations = LyricTimingGestureContract.doubleTapRetainedViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 3：行单击三态语义仍在（调整态换行 / 跟唱点句 / 普通跳播）")
    func lineSingleTapRetained() throws {
        let sources = try LyricTimingGestureFixture.loadSources()
        let violations = LyricTimingGestureContract.singleTapRetainedViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }
}

// MARK: - 自证（合成输入必红/必绿）

struct LyricTimingGestureSelfProofTests {
    private let overlay = LyricTimingGestureContract.overlayPath
    private let lyricsView = LyricTimingGestureContract.lyricsViewPath
    private let lyricsContent = LyricTimingGestureContract.lyricsContentPath

    private var goodOverlay: String {
        """
        enum LyricTimingAdjustGesture {
            static let enterHoldDuration: TimeInterval = 0.5
            static let pageDoubleTapWindow: TimeInterval = 0.3
        }
        struct M: ViewModifier {
            func body(content: Content) -> some View {
                content.gesture(
                    LongPressGesture(minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                )
            }
        }
        """
    }

    private var goodLyricsView: String {
        """
        ZStack { Text("x") }
            .highPriorityGesture(
                TapGesture(count: 2)
                    .onEnded {
                        karaoke.toggleKaraokeMode()
                    }
            )
        """
    }

    private var goodLyricsContent: String {
        """
        Text("x")
            .onTapGesture {
                if adjustTargetIndex != nil {
                    adjustTargetIndex = index
                } else if karaoke.isKaraokeOn {
                    karaoke.clickLine(index: index)
                } else {
                    karaoke.seekToLyricLine(index)
                }
            }
        """
    }

    @Test("自证：阈值常量 + 常量手势 ⇒ 绿；缺常量 / 硬编码 0.35 / 改小 / 仅注释 / 重复 / 文件缺失 ⇒ 红")
    func syntheticOverlay() {
        #expect(LyricTimingGestureContract.overlayViolations(sources: [overlay: goodOverlay]).isEmpty)

        let missingWindow = goodOverlay.replacingOccurrences(
            of: "static let pageDoubleTapWindow: TimeInterval = 0.3",
            with: ""
        )
        #expect(!LyricTimingGestureContract.overlayViolations(sources: [overlay: missingWindow]).isEmpty)

        let regressedValue = goodOverlay.replacingOccurrences(
            of: "static let enterHoldDuration: TimeInterval = 0.5",
            with: "static let enterHoldDuration: TimeInterval = 0.35"
        )
        #expect(!LyricTimingGestureContract.overlayViolations(sources: [overlay: regressedValue]).isEmpty)

        let hardcoded = goodOverlay.replacingOccurrences(
            of: "LongPressGesture(minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)",
            with: "LongPressGesture(minimumDuration: 0.35)"
        )
        #expect(!LyricTimingGestureContract.overlayViolations(sources: [overlay: hardcoded]).isEmpty)

        let commentedOnly = goodOverlay.replacingOccurrences(
            of: "LongPressGesture(minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)",
            with: "// LongPressGesture(minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)"
        )
        #expect(!LyricTimingGestureContract.overlayViolations(sources: [overlay: commentedOnly]).isEmpty)

        let duplicated = goodOverlay + "\n// dup\nlet second = LongPressGesture(" +
            "minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)"
        #expect(!LyricTimingGestureContract.overlayViolations(sources: [overlay: duplicated]).isEmpty)

        #expect(!LyricTimingGestureContract.overlayViolations(sources: [:]).isEmpty)
    }

    @Test("自证：双击跟唱手势齐全 ⇒ 绿；缺任一 token / 仅注释 / 文件缺失 ⇒ 红")
    func syntheticLyricsView() {
        #expect(LyricTimingGestureContract.doubleTapRetainedViolations(sources: [lyricsView: goodLyricsView]).isEmpty)

        let noHighPriority = goodLyricsView.replacingOccurrences(
            of: ".highPriorityGesture(",
            with: ".gesture("
        )
        #expect(!LyricTimingGestureContract.doubleTapRetainedViolations(
            sources: [lyricsView: noHighPriority]
        ).isEmpty)

        let singleTap = goodLyricsView.replacingOccurrences(
            of: "TapGesture(count: 2)",
            with: "TapGesture(count: 1)"
        )
        #expect(!LyricTimingGestureContract.doubleTapRetainedViolations(
            sources: [lyricsView: singleTap]
        ).isEmpty)

        let noToggle = goodLyricsView.replacingOccurrences(
            of: "karaoke.toggleKaraokeMode()",
            with: ""
        )
        #expect(!LyricTimingGestureContract.doubleTapRetainedViolations(
            sources: [lyricsView: noToggle]
        ).isEmpty)

        let commentedOut = goodLyricsView.replacingOccurrences(
            of: ".highPriorityGesture(",
            with: "// .highPriorityGesture("
        )
        #expect(!LyricTimingGestureContract.doubleTapRetainedViolations(
            sources: [lyricsView: commentedOut]
        ).isEmpty)

        #expect(!LyricTimingGestureContract.doubleTapRetainedViolations(sources: [:]).isEmpty)
    }

    @Test("自证：行单击三态齐全 ⇒ 绿；缺任一语义 / 仅注释 / 文件缺失 ⇒ 红")
    func syntheticLyricsContent() {
        #expect(LyricTimingGestureContract.singleTapRetainedViolations(
            sources: [lyricsContent: goodLyricsContent]
        ).isEmpty)

        let noTargetSwitch = goodLyricsContent.replacingOccurrences(
            of: "adjustTargetIndex = index",
            with: ""
        )
        #expect(!LyricTimingGestureContract.singleTapRetainedViolations(
            sources: [lyricsContent: noTargetSwitch]
        ).isEmpty)

        let noKaraokeClick = goodLyricsContent.replacingOccurrences(
            of: "karaoke.clickLine(index: index)",
            with: ""
        )
        #expect(!LyricTimingGestureContract.singleTapRetainedViolations(
            sources: [lyricsContent: noKaraokeClick]
        ).isEmpty)

        let noSeek = goodLyricsContent.replacingOccurrences(
            of: "karaoke.seekToLyricLine(index)",
            with: ""
        )
        #expect(!LyricTimingGestureContract.singleTapRetainedViolations(
            sources: [lyricsContent: noSeek]
        ).isEmpty)

        let commentedOut = goodLyricsContent.replacingOccurrences(
            of: ".onTapGesture {",
            with: "// .onTapGesture {"
        )
        #expect(!LyricTimingGestureContract.singleTapRetainedViolations(
            sources: [lyricsContent: commentedOut]
        ).isEmpty)

        #expect(!LyricTimingGestureContract.singleTapRetainedViolations(sources: [:]).isEmpty)
    }
}
