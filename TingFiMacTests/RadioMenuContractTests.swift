//
//  RadioMenuContractTests.swift
//  TingFiMacTests
//
//  T13 种子电台：形状契约（源码扫描型，照仓库既有 ContractTests 风格）。
//
//  守护四件事：
//    ① 菜单内容只有一处实现，所有挂点都复用它（禁止复制菜单）；
//    ② 续批只有一处触发（曲目切换），不允许第二套定时器 / 轮询；
//    ③ 不出现第二套推荐评分 / 归一化实现（复用现有 Recommendation* 入口）；
//    ④ 8 种语言文案齐全，视图代码不硬编码中文。
//

import Foundation
import XCTest

final class RadioMenuContractTests: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct SourceFile {
        let path: String
        let code: String
    }

    private func swiftSources() throws -> [SourceFile] {
        let root = repositoryRoot.appendingPathComponent("TingFi", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            throw NSError(domain: "RadioMenuContractTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法枚举 TingFi/（fail-closed）"])
        }
        var files: [SourceFile] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            let relative = url.path.replacingOccurrences(of: repositoryRoot.path + "/", with: "")
            files.append(SourceFile(path: relative, code: stripComments(source)))
        }
        return files.sorted { $0.path < $1.path }
    }

    /// 去掉行注释（扫描判据不看注释，避免「注释里写一遍」骗绿）。
    private func stripComments(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let range = line.range(of: "//") else { return String(line) }
                return String(line[..<range.lowerBound])
            }
            .joined(separator: "\n")
    }

    private func filesContaining(_ needle: String) throws -> [String] {
        try swiftSources().filter { $0.code.contains(needle) }.map(\.path)
    }

    // MARK: ① 菜单唯一实现 + 挂点

    func testRadioMenuContentHasSingleImplementation() throws {
        let declarations = try filesContaining("struct RadioMenuContent")
        XCTAssertEqual(declarations, ["TingFi/Views/Shared/RadioMenuContent.swift"])
    }

    func testEveryMenuHostUsesSharedContent() throws {
        let hosts = [
            "TingFi/Views/Player/TrackRowView.swift",
            "TingFi/Views/Library/SearchResultsViews+SongRow.swift",
            "TingFi/Views/Player/PlayerView+TitleAndLyrics.swift",
            "TingFi/Mac/MacTrackContextMenu.swift",
            "TingFi/Mac/MacPlayerToolbarDrawer.swift",
            "TingFi/Mac/MacMiniPlayerCard.swift",
        ]
        let all = try swiftSources()
        for host in hosts {
            guard let file = all.first(where: { $0.path == host }) else {
                XCTFail("缺少菜单挂点文件：\(host)")
                continue
            }
            XCTAssertTrue(
                file.code.contains("RadioMenuContent(track:"),
                "\(host) 必须复用 RadioMenuContent（禁止复制菜单项）"
            )
        }
    }

    func testRadioActionsAreOnlyCalledFromSharedMenu() throws {
        XCTAssertEqual(try filesContaining("radio.startRadio("), ["TingFi/Views/Shared/RadioMenuContent.swift"])
        XCTAssertEqual(try filesContaining("radio.setMode("), ["TingFi/Views/Shared/RadioMenuContent.swift"])
        XCTAssertEqual(try filesContaining("radio.endRadio("), ["TingFi/Views/Shared/RadioMenuContent.swift"])
    }

    // MARK: ② 续批唯一触发点

    func testRefillHasExactlyOneTrigger() throws {
        let files = try swiftSources()
        let callSites = files.flatMap { file in
            file.code.components(separatedBy: "await refillNow()").dropFirst().map { _ in file.path }
        }
        XCTAssertEqual(callSites, ["TingFi/Services/RadioController.swift"])
        let controller = try XCTUnwrap(files.first { $0.path == "TingFi/Services/RadioController.swift" })
        XCTAssertTrue(controller.code.contains("func handleTrackChanged()"))
        XCTAssertFalse(controller.code.contains("Timer"), "续批不得引入定时器 / 轮询")
    }

    // MARK: ③ 不出现第二套推荐评分

    func testNoSecondRecommendationScoringImplementation() throws {
        XCTAssertEqual(try filesContaining("enum RecommendationScorer"), ["TingFi/Services/RecommendationScoring.swift"])
        XCTAssertEqual(try filesContaining("enum RecommendationRankerV3"), ["TingFi/Services/RecommendationRankerV3.swift"])

        let session = try XCTUnwrap(
            try swiftSources().first { $0.path == "TingFi/Services/RadioSession.swift" }
        )
        XCTAssertFalse(session.code.contains("RecommendationScorer"))
        XCTAssertFalse(session.code.contains("RecommendationRankerV3"))
        XCTAssertFalse(session.code.contains("static func artistKey("), "归一化必须复用 RecommendationLibraryMatcher")
    }

    func testRadioIsLocalOnly() throws {
        let session = try XCTUnwrap(
            try swiftSources().first { $0.path == "TingFi/Services/RadioSession.swift" }
        )
        for forbidden in ["URLSession", "NeteaseOnlineClient", "LastFMClient", "acoustic", "MFCC"] {
            XCTAssertFalse(session.code.contains(forbidden), "电台不得引入外部源 / 声学特征：\(forbidden)")
        }
    }

    // MARK: ④ 本地化 / 组合根

    func testAllEightLocalesHaveRadioStrings() throws {
        let keys = [
            "radio_start",
            "radio_active",
            "radio_more_like",
            "radio_more_obscure",
            "radio_mode_more_like",
            "radio_mode_more_obscure",
            "radio_end",
        ]
        let locales = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "ru"]
        for locale in locales {
            let url = repositoryRoot
                .appendingPathComponent("TingFi/Resources/\(locale).lproj/Localizable.strings")
            let content = try String(contentsOf: url, encoding: .utf8)
            for key in keys {
                XCTAssertTrue(content.contains("\"\(key)\" ="), "\(locale) 缺少 \(key)")
            }
        }
    }

    func testRadioMenuDoesNotHardcodeChinese() throws {
        let file = try XCTUnwrap(
            try swiftSources().first { $0.path == "TingFi/Views/Shared/RadioMenuContent.swift" }
        )
        let hasCJK = file.code.unicodeScalars.contains { scalar in
            (0x4E00 ... 0x9FFF).contains(scalar.value) || (0x3400 ... 0x4DBF).contains(scalar.value)
        }
        XCTAssertFalse(hasCJK, "菜单文案必须走 .localized，不得硬编码中文")
    }

    func testCompositionRootsInjectRadioController() throws {
        let roots = [
            "TingFi/TingFiApp.swift",
            "TingFi/TingFiMacApp.swift",
            "TingFi/Mac/MacDesktopWindowsManager.swift",
        ]
        let all = try swiftSources()
        for path in roots {
            let file = try XCTUnwrap(all.first { $0.path == path }, "缺少组合根：\(path)")
            XCTAssertTrue(file.code.contains(".environment(RadioRuntime.controller)"), "\(path) 未装配电台控制器")
        }
    }
}
