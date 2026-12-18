//
//  MacWidgetContractTests.swift
//  TingFiMacTests
//
//  T8 macOS 小组件的形状契约（照抄仓库既有契约测试风格：源码静态扫描 + 剥注释 + fail-closed）：
//    1. 可交互：三播控 Button(intent:) + 接下来点行播放命令（携带 stableId）；
//    2. 尺寸口径：mac 声明 small + medium + large，iOS 三个尺寸保持原样；
//    3. 背景：播放态用 App 预渲染的 backdrop（不再出现 FF6B9D / 粉色占位 / WidgetTheme），
//       空态用中性系统材质；改坏/删掉 token 必须变红；
//    4. App Group 两侧一致：widget entitlements = 主 App entitlements = 快照常量；
//    5. kind 单一真源：字面量只出现在 MacWidgetSnapshot.swift，其余走 MacWidgetKind.player；
//    6. 写盘后必刷新：App 侧 reloadTimelines(ofKind: MacWidgetKind.player)；
//    7. 命令通道：App Group 命令文件队列（共享文件双端登记，App 侧按 stableId 找队列项）。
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

    // MARK: - 1. 可交互

    func testMacWidgetCarriesThreeTransportButtons() throws {
        let code = try swiftFiles(in: "MacWidget").map(\.code).joined(separator: "\n")
        XCTAssertTrue(code.contains("Button(intent: MacWidgetPreviousTrackIntent())"), "缺上一首按钮")
        XCTAssertTrue(code.contains("Button(intent: MacWidgetPlayPauseIntent())"), "缺播放暂停按钮")
        XCTAssertTrue(code.contains("Button(intent: MacWidgetNextTrackIntent())"), "缺下一首按钮")
    }

    func testMacWidgetCarriesUpNextPlayCommandWithStableID() throws {
        let views = try source(at: "MacWidget/MacPlayerWidgetViews.swift")
        XCTAssertTrue(views.contains("Button(intent: MacWidgetPlayUpNextIntent(stableId: stableId))"))
        let intents = try source(at: "TingFi/Mac/Widget/MacWidgetPlaybackIntents.swift")
        XCTAssertTrue(intents.contains("struct MacWidgetPlayUpNextIntent: AudioPlaybackIntent"))
        XCTAssertTrue(intents.contains("@Parameter(title: \"Track\")"))
        XCTAssertTrue(intents.contains("upNextStableId: trimmed"))
    }

    // MARK: - 2. 尺寸

    func testMacWidgetDeclaresSmallMediumLarge() throws {
        let code = try source(at: "MacWidget/MacPlayerWidget.swift")
        XCTAssertTrue(code.contains(".supportedFamilies([.systemSmall, .systemMedium, .systemLarge])"))
    }

    func testIOSWidgetFamiliesUnchanged() throws {
        let code = try source(at: "PlayerWidget/PlayerWidget.swift")
        XCTAssertTrue(code.contains(".supportedFamilies([.systemSmall, .systemMedium, .systemLarge])"))
        // iOS 播控仍然存在（macOS 分支不得把它删掉）。
        XCTAssertTrue(code.contains("WidgetPlaybackControls("))
    }

    // MARK: - 2b. 背景 / 空态

    func testMacWidgetRejectsLegacyPinkPlaceholder() throws {
        let forbidden = ["FF6B9D", "defaultHex", "WidgetTheme", "MacWidgetStyle"]
        for file in try swiftFiles(in: "MacWidget") {
            for token in forbidden {
                XCTAssertFalse(
                    file.code.contains(token),
                    "macOS 小组件仍出现旧粉色占位 token：\(file.path) 含 \(token)"
                )
            }
        }
    }

    func testMacWidgetBackgroundUsesBackdropAndNeutralEmptyMaterial() throws {
        let provider = try source(at: "MacWidget/MacPlayerWidget.swift")
        XCTAssertTrue(provider.contains("store.loadBackdropData()"), "provider 必须读取 App 预渲染的毛玻璃底图")
        XCTAssertTrue(provider.contains("containerBackground(for: .widget)"))
        XCTAssertTrue(provider.contains("MacWidgetBackgroundView(entry: entry)"))
        let views = try source(at: "MacWidget/MacPlayerWidgetViews.swift")
        XCTAssertTrue(views.contains("entry.backdrop"), "背景视图必须使用 backdrop")
        XCTAssertTrue(views.contains("Rectangle().fill(.regularMaterial)"), "空态必须是中性系统材质")
        XCTAssertTrue(views.contains("if entry.snapshot.isEmpty"))
        XCTAssertTrue(views.contains("MacWidgetEmptyState(family: family)"))
    }

    func testPublisherGeneratesBackdropWithSharedBlurCache() throws {
        let code = try source(at: "TingFi/Mac/Widget/PlayerEngine+MacWidget.swift")
        XCTAssertTrue(code.contains("ArtworkBlurCache.render(source:"), "毛玻璃必须复用 App 既有预渲染实现")
        XCTAssertTrue(code.contains("store.writeBackdrop("))
        XCTAssertTrue(code.contains("store.removeBackdrop()"))
        XCTAssertTrue(code.contains("backdropFileName: backdropFileName"))
    }

    // MARK: - 2c. 命令通道

    func testSharedCommandFilesRegisteredInAllThreeTargets() throws {
        let pbx = try String(
            contentsOf: repoRoot.appendingPathComponent("TingFi.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        let lines = pbx.split(separator: "\n").map { raw -> String in
            var text = raw.trimmingCharacters(in: .whitespaces)
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: ","))
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return text
        }
        for entry in ["Mac/Widget/MacWidgetCommand.swift", "Mac/Widget/MacWidgetPlaybackIntents.swift"] {
            let count = lines.filter { $0 == entry }.count
            XCTAssertEqual(count, 3, "\(entry) 需同时登记：iOS 例外表 + Mac 白名单 + Widget 白名单（实际 \(count)）")
        }
    }

    func testCommandBridgeExecutesCommandsAndReloads() throws {
        let bridge = try source(at: "TingFi/Mac/Widget/MacWidgetCommandBridge.swift")
        XCTAssertTrue(bridge.contains("drainPendingCommands()"))
        XCTAssertTrue(bridge.contains("firstIndex(where: { $0.stableId == stableId })"))
        XCTAssertTrue(bridge.contains("jumpToQueueIndex(index)"))
        XCTAssertTrue(bridge.contains("engine.togglePlayPause()"))
        XCTAssertTrue(bridge.contains("await engine.previousTrack()"))
        XCTAssertTrue(bridge.contains("await engine.nextTrack()"))
        XCTAssertTrue(bridge.contains("reloadTimelines(ofKind: MacWidgetKind.player)"))
    }

    func testWidgetIntentsShareOneCommandQueue() throws {
        let intents = try source(at: "TingFi/Mac/Widget/MacWidgetPlaybackIntents.swift")
        XCTAssertTrue(intents.contains("store.enqueueCommand(command)"))
        XCTAssertTrue(intents.contains("MacWidgetIntentRunner.submit("))
        XCTAssertFalse(intents.contains("WidgetPlaybackCommandCenter"), "不得复用/改写 iOS 进程内 handler 语义")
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
