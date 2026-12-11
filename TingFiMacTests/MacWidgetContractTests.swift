//
//  MacWidgetContractTests.swift
//  TingFiMacTests
//
//  T8 macOS 小组件的形状契约（照抄仓库既有契约测试风格：源码静态扫描 + 剥注释 + fail-closed）：
//    1. macOS 小组件只读：MacWidget/ 下不得出现播控按钮 / AppIntent；
//    2. 尺寸口径：mac 只声明 medium + large，iOS 三个尺寸保持原样；
//    3. App Group 两侧一致：widget entitlements = 主 App entitlements = 快照常量；
//    4. kind 单一真源：字面量只出现在 MacWidgetSnapshot.swift，其余走 MacWidgetKind.player；
//    5. 写盘后必刷新：App 侧 reloadTimelines(ofKind: MacWidgetKind.player)。
//

import Foundation
import XCTest

final class MacWidgetContractTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    private func source(at relativePath: String) throws -> String {
        let url = repoRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("缺少源文件：\(relativePath)（fail-closed）")
            return ""
        }
        return stripComments(try String(contentsOf: url, encoding: .utf8))
    }

    private func swiftFiles(in relativeDirectory: String) throws -> [(path: String, code: String)] {
        let base = repoRoot.appendingPathComponent(relativeDirectory, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            XCTFail("无法枚举 \(relativeDirectory)（fail-closed）")
            return []
        }
        var files: [(String, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = url.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            files.append((relative, stripComments(try String(contentsOf: url, encoding: .utf8))))
        }
        XCTAssertFalse(files.isEmpty, "\(relativeDirectory) 下没有 Swift 源文件")
        return files.sorted { $0.0 < $1.0 }
    }

    /// 去掉 // 行注释与 /* */ 块注释（保持换行，行号不变）。
    private func stripComments(_ source: String) -> String {
        var result: [Character] = []
        var index = source.startIndex
        var inBlock = false
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            if inBlock {
                if character == "*", next < source.endIndex, source[next] == "/" {
                    inBlock = false
                    result.append(" ")
                    result.append(" ")
                    index = source.index(after: next)
                    continue
                }
                result.append(character == "\n" ? "\n" : " ")
                index = next
                continue
            }
            if character == "/", next < source.endIndex, source[next] == "/" {
                var cursor = index
                while cursor < source.endIndex, source[cursor] != "\n" {
                    cursor = source.index(after: cursor)
                }
                index = cursor
                continue
            }
            if character == "/", next < source.endIndex, source[next] == "*" {
                inBlock = true
                result.append(" ")
                result.append(" ")
                index = source.index(after: next)
                continue
            }
            result.append(character)
            index = next
        }
        return String(result)
    }

    // MARK: - 1. macOS 只读

    func testMacWidgetSourcesCarryNoPlaybackControl() throws {
        let forbidden = ["Button(", "Button {", "AppIntent", "openAppWhenRun", "WidgetPlayPauseIntent", "WidgetSkipIntent"]
        for file in try swiftFiles(in: "MacWidget") {
            for token in forbidden {
                XCTAssertFalse(
                    file.code.contains(token),
                    "macOS 小组件出现播控 action：\(file.path) 含 \(token)"
                )
            }
        }
    }

    // MARK: - 2. 尺寸

    func testMacWidgetDeclaresOnlyMediumAndLarge() throws {
        let code = try source(at: "MacWidget/MacPlayerWidget.swift")
        XCTAssertTrue(code.contains(".supportedFamilies([.systemMedium, .systemLarge])"))
        XCTAssertFalse(code.contains(".systemSmall"))
    }

    func testIOSWidgetFamiliesUnchanged() throws {
        let code = try source(at: "PlayerWidget/PlayerWidget.swift")
        XCTAssertTrue(code.contains(".supportedFamilies([.systemSmall, .systemMedium, .systemLarge])"))
        // iOS 播控仍然存在（macOS 分支不得把它删掉）。
        XCTAssertTrue(code.contains("WidgetPlaybackControls("))
    }

    // MARK: - 3. App Group 一致

    func testAppGroupIdentifierMatchesBothEntitlements() throws {
        let group = "B6FA37AYT5.dsqcommon"
        let widgetEntitlements = try String(
            contentsOf: repoRoot.appendingPathComponent("MacWidget/MacWidget.entitlements"),
            encoding: .utf8
        )
        let appEntitlements = try String(
            contentsOf: repoRoot.appendingPathComponent("TingFiMac.entitlements"),
            encoding: .utf8
        )
        let sharedModel = try String(
            contentsOf: repoRoot.appendingPathComponent("TingFi/Mac/Widget/MacWidgetSnapshot.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(widgetEntitlements.contains(group))
        XCTAssertTrue(appEntitlements.contains(group))
        XCTAssertTrue(sharedModel.contains(group))
    }

    func testWidgetIsSandboxed() throws {
        let entitlements = try String(
            contentsOf: repoRoot.appendingPathComponent("MacWidget/MacWidget.entitlements"),
            encoding: .utf8
        )
        XCTAssertTrue(entitlements.contains("com.apple.security.app-sandbox"))
    }

    // MARK: - 4. kind 单一真源

    func testWidgetKindLiteralAppearsOnlyInSharedModel() throws {
        let hits = (try swiftFiles(in: "MacWidget") + swiftFiles(in: "TingFi/Mac/Widget"))
            .filter { $0.code.contains("\"TingFiMacPlayerWidget\"") }
            .map(\.path)
        XCTAssertEqual(hits, ["TingFi/Mac/Widget/MacWidgetSnapshot.swift"])
    }

    // MARK: - 5. 写盘后刷新

    func testPublisherReloadsTimelineAfterWrite() throws {
        let code = try source(at: "TingFi/Mac/Widget/PlayerEngine+MacWidget.swift")
        XCTAssertTrue(code.contains("WidgetCenter.shared.reloadTimelines(ofKind: MacWidgetKind.player)"))
    }

    func testWidgetProviderReadsSharedStore() throws {
        let code = try source(at: "MacWidget/MacPlayerWidget.swift")
        XCTAssertTrue(code.contains("MacWidgetStore.resolve()"))
        XCTAssertTrue(code.contains("store.loadSnapshot()"))
        XCTAssertTrue(code.contains("snapshot: .empty"), "读不到容器必须回落空态")
    }
}
