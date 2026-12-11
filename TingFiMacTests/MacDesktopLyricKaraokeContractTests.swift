//
//  MacDesktopLyricKaraokeContractTests.swift
//  TingFiMacTests
//
//  桌面歌词逐字高亮（T2）契约：
//  - 主行必须走双端共享 `LyricKaraokeText`（时间轴 / 上色只有这一份实现）；
//  - 无 charTimings 的旧歌词必须回退整行白字（与改前视觉一致）；
//  - 逐字高频刷新只在「播放中 + 当前行有逐字时间」时启用，其余回到 0.2s 切句定时器；
//  - 浮窗是手工 NSHostingView，强调色必须由装配点注入（逐字填充色 = 播放页强调色）。
//
//  扫描口径：先剥注释（注释里引用旧写法/反例不算违规），fail-closed —— 找不到锚点即失败。
//

import Foundation
import XCTest

final class MacDesktopLyricKaraokeContractTests: XCTestCase {
    // MARK: - 夹具

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 剥掉整行与行尾注释：文档里写的反例不算违规（与仓库既有契约测试同口径）。
    private func codeOnly(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let range = line.range(of: "//") else { return String(line) }
                return String(line[..<range.lowerBound])
            }
            .joined(separator: "\n")
    }

    /// 取 `marker`（末尾含左括号）之后配对的 `(...)` 内容，不含外层括号。
    private func parenthesizedBody(after marker: String, in source: String) -> String? {
        guard let range = source.range(of: marker) else { return nil }
        var depth = 1
        var index = range.upperBound
        var body = ""
        while index < source.endIndex {
            let character = source[index]
            if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { return body }
            }
            body.append(character)
            index = source.index(after: index)
        }
        return nil
    }

    /// 取 `marker`（末尾含左花括号）之后配对的花括号内容，不含外层括号。
    private func bracedBody(after marker: String, in source: String) -> String? {
        guard let range = source.range(of: marker) else { return nil }
        var depth = 1
        var index = range.upperBound
        var body = ""
        while index < source.endIndex {
            let character = source[index]
            if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return body }
            }
            body.append(character)
            index = source.index(after: index)
        }
        return nil
    }

    /// `marker` 之后第一个 `} else {` 的块内容（只找该 marker 之后的分支）。
    private func elseBody(after marker: String, in source: String) -> String? {
        guard let anchor = source.range(of: marker) else { return nil }
        let tail = String(source[anchor.upperBound...])
        guard let elseRange = tail.range(of: "} else {") else { return nil }
        return bracedBody(after: "} else {", in: String(tail[elseRange.lowerBound...]))
    }

    // MARK: - 契约

    func testDesktopLyricMainLineUsesSharedKaraokeText() throws {
        let code = codeOnly(try source("TingFi/Mac/MacDesktopWindowViews.swift"))
        let call = try XCTUnwrap(
            parenthesizedBody(after: "LyricKaraokeText(", in: code),
            "T2：桌面歌词主行必须走共享 LyricKaraokeText（不得自己拼一套逐字渲染）"
        )

        XCTAssertTrue(call.contains("text: line.displayText"), "显示文本用 LyricsLine.displayText（与 meaningfulOffsets 同口径）")
        XCTAssertTrue(call.contains("timings: timings"), "逐字时间只取当前行 charTimings")
        XCTAssertTrue(
            call.contains("time: player.playbackTime - lyricOffset"),
            "T2：时间轴必须是 playbackTime − lyricOffset（与行级高亮同一条，禁止第二套偏移）"
        )
        XCTAssertTrue(
            call.contains("baseColor: appAccentColor.opacity(LyricKaraokeText.unfilledOpacity)"),
            "未唱底色与播放页同值（unfilledOpacity）"
        )
        XCTAssertTrue(call.contains("accentColor: appAccentColor"), "已唱色与播放页同值（appAccentColor）")
        XCTAssertFalse(code.contains("filledCount("), "T2：桌面歌词不得复制填充进度逻辑")
        XCTAssertFalse(code.contains("AttributedString("), "T2：上色只在 LyricKaraokeText 里构建 AttributedString")
    }

    func testLegacyLyricWithoutCharTimingsFallsBackToWholeWhiteLine() throws {
        let code = codeOnly(try source("TingFi/Mac/MacDesktopWindowViews.swift"))
        XCTAssertTrue(
            code.contains("if let timings = line.charTimings, !timings.isEmpty"),
            "T2：只有带逐字时间的行才进逐字分支（空数组同样回退）"
        )

        let fallback = try XCTUnwrap(
            elseBody(after: "if let timings = line.charTimings, !timings.isEmpty {", in: code),
            "T2：无 charTimings 必须有整行回退分支"
        )
        XCTAssertTrue(fallback.contains("Text(line.displayText)"), "回退分支渲染整行原文")
        XCTAssertTrue(fallback.contains(".foregroundColor(.white)"), "回退分支保持改前整行白字（无填充色差）")
        XCTAssertFalse(fallback.contains("LyricKaraokeText("), "回退分支不得再走逐字视图")
    }

    func testKaraokeRefreshIsHighFrequencyOnlyWhilePlaying() throws {
        let code = codeOnly(try source("TingFi/Mac/MacDesktopWindowViews.swift"))
        XCTAssertTrue(code.contains("TimelineView("), "T2：逐字行用 TimelineView 提供高于 0.2s 的刷新")
        XCTAssertTrue(code.contains(".animation(minimumInterval:"), "T2：刷新走 .animation 节拍（带间隔上限）")
        XCTAssertTrue(code.contains("1.0 / 15.0"), "T2：节拍上限 15Hz（不是给整个浮窗挂 60Hz）")
        XCTAssertTrue(code.contains("paused: !player.isPlaying"), "T2：暂停时时间轴必须停（控功耗）")
        XCTAssertTrue(code.contains("Timer.publish(every: 0.2"), "无逐字数据 / 暂停时仍由原 0.2s 定时器切句")
    }

    func testLyricPanelInjectsAppAccentColor() throws {
        let code = codeOnly(try source("TingFi/Mac/MacDesktopWindowsManager.swift"))
        let rootBody = try XCTUnwrap(
            bracedBody(after: "private func rootView(for kind: PanelKind) -> some View {", in: code),
            "找不到浮窗装配函数 rootView(for:)：装配口径可能已改动"
        )
        let lyricStart = try XCTUnwrap(rootBody.range(of: "case .lyric:"), "浮窗装配缺 case .lyric")
        let lyricCase = String(rootBody[lyricStart.upperBound...].prefix(800))

        XCTAssertTrue(
            lyricCase.contains("AccentInjector {"),
            "T2：手工 hosting 的歌词窗必须注入 appAccentColor，否则逐字填充色回落系统强调色（与播放页不一致）"
        )
        XCTAssertTrue(lyricCase.contains(".environment(PlayerEngine.shared)"), "歌词窗仍需注入 PlayerEngine")
        XCTAssertTrue(lyricCase.contains(".environment(KaraokeController.shared)"), "歌词窗仍需注入 KaraokeController")
    }

    // MARK: - 纯逻辑：无 charTimings → 无填充进度 → 回退整行

    func testLegacyLineWithoutCharTimingsHasNoFillProgress() throws {
        // 旧歌词缓存 JSON 没有 charTimings 键 → decodeIfPresent 得 nil。
        let legacyJSON = #"{"timestamp":12.5,"text":"旧歌词没有逐字时间"}"#
        let line = try JSONDecoder().decode(LyricsLine.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(line.charTimings, "旧歌词解出来必须没有 charTimings")

        // 无逐字数据 ⇒ filledCount 返回 nil ⇒ 桌面歌词回退整行渲染（不得出现半截填充色）。
        XCTAssertNil(
            LyricKaraokeProgress.filledCount(time: 99, timings: line.charTimings ?? []),
            "无 charTimings 时不得产生填充进度"
        )

        // 反向验证：同一入口在有逐字时间时必须给出进度（防上面因常量恒 pass）。
        let timings = [LyricCharTiming(start: 1, end: 1.2), LyricCharTiming(start: 1.2, end: 1.4)]
        XCTAssertEqual(LyricKaraokeProgress.filledCount(time: 1.3, timings: timings), 2)
    }
}
