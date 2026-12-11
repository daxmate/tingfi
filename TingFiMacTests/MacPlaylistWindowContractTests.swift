//
//  MacPlaylistWindowContractTests.swift
//  TingFiMacTests
//
//  T9 歌单独立窗口的形状契约（照抄仓库既有契约测试风格：源码静态扫描 + fail-closed）：
//    1. 场景注册唯一：WindowGroup(id:) 只在 macOS 组合根出现一次，值类型 = String（歌单 slug）；
//    2. 打开入口唯一：全仓只有 MacPlaylistWindowView.swift 的 opener 调 openWindow(id:)；
//    3. 通知唯一：.playlistsChanged 仍只有既有那一个 post 点（窗口不新增第二处）。
//
//  扫描前剥掉注释：注释里引用旧写法 / 反例不算违规。
//

import Foundation
import XCTest

final class MacPlaylistWindowContractTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    private struct SourceFile {
        let path: String
        let code: String
    }

    private func scannedSources() throws -> [SourceFile] {
        let base = repoRoot.appendingPathComponent("TingFi", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            XCTFail("无法枚举 TingFi/（fail-closed）")
            return []
        }
        var files: [SourceFile] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = url.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            let raw = try String(contentsOf: url, encoding: .utf8)
            files.append(SourceFile(path: relative, code: stripComments(raw)))
        }
        return files.sorted { $0.path < $1.path }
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

    private func occurrences(of token: String, in code: String) -> Int {
        guard !token.isEmpty else { return 0 }
        var count = 0
        var searchStart = code.startIndex
        while let range = code.range(of: token, range: searchStart ..< code.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    // MARK: - 1. 场景注册唯一

    func testPlaylistWindowSceneRegisteredOnceInMacCompositionRoot() throws {
        let files = try scannedSources()
        XCTAssertGreaterThan(files.count, 100, "扫到的生产源文件过少，仓库根推导可能失效")

        // 带值类型的 WindowGroup 只允许出现在 macOS 组合根（其余窗口场景不是值驱动）
        let sceneFiles = files.filter {
            occurrences(of: "WindowGroup(", in: $0.code) > 0 && $0.code.contains("for: String.self")
        }.map(\.path)
        XCTAssertEqual(
            sceneFiles,
            ["TingFi/TingFiMacApp.swift"],
            "歌单窗口场景必须只在 macOS 组合根注册一次"
        )

        let root = files.first { $0.path == "TingFi/TingFiMacApp.swift" }?.code ?? ""
        XCTAssertTrue(
            root.contains("id: MacPlaylistWindowRules.windowID"),
            "组合根必须用唯一场景 id 常量注册歌单窗口"
        )
        XCTAssertTrue(
            root.contains("for: String.self"),
            "歌单窗口的值类型必须是 String（歌单 slug），不得改成对象绑定"
        )
    }

    // MARK: - 2. 打开入口唯一

    func testOpenWindowCallSiteIsUnique() throws {
        let files = try scannedSources()
        // 视图侧禁止直接调 openWindow(id:)：一律经 MacPlaylistWindowOpener（唯一调用点）。
        let direct = files.filter { occurrences(of: "openWindow(id:", in: $0.code) > 0 }
            .map(\.path)
        XCTAssertEqual(direct, [], "禁止绕过 MacPlaylistWindowOpener 直接调 openWindow(id:)")

        let opener = files.filter {
            occurrences(of: "action(id: MacPlaylistWindowRules.windowID", in: $0.code) > 0
        }.map(\.path)
        XCTAssertEqual(
            opener,
            ["TingFi/Mac/MacPlaylistWindowView.swift"],
            "打开歌单窗口必须只经 MacPlaylistWindowOpener 一个入口"
        )
    }

    // MARK: - 3. .playlistsChanged 唯一 post 点未被新增

    func testPlaylistsChangedStillPostedExactlyOnce() throws {
        let files = try scannedSources()
        let holders = files.filter {
            occurrences(of: "post(name: .playlistsChanged", in: $0.code) > 0
        }.map(\.path)
        XCTAssertEqual(
            holders,
            ["TingFi/Services/AppCoordinator+ImportExport.swift"],
            ".playlistsChanged 只允许既有唯一 post 点；歌单窗口只能订阅，不得自己广播"
        )
    }
}
