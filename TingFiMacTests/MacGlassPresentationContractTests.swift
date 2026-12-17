//
//  MacGlassPresentationContractTests.swift
//  TingFiMacTests
//
//  macOS 毛玻璃呈现层统一入口的**形状契约**（2026-12-17，用户拍板：玻璃必须从同一个地方取）。
//
//  为什么是纯文本契约：2.9.0 后新增页面各自手写/漏写玻璃（同步设备 popover、网络曲库 sheet、
//  排序方案 sheet、封面搜索 sheet、歌单独立窗口 5 处）。配方与判据已经唯一，但「呈现点必须走
//  统一入口」只能靠形状守卫锁死；再加内容根手写 .macSheetGlass() 会导致同窗叠层。
//
//  守卫（全部 fail-closed：仓库根 / 文件 / 工程文件读不到 = 红）：
//    ① TingFi/Mac/**/*.swift 禁止裸 .sheet( / .popover(（统一入口定义在共享文件，调用方必须走
//       .macGlassSheet(...) / .macGlassPopover(...)）；
//    ② macOS 可达的共享文件（Mac 白名单里 TingFi/Mac 之外的文件）只允许统一入口定义文件
//       MacGlassPresentation.swift 出现裸呈现 API；其余共享文件必须走统一入口（覆盖
//       TrackSortPresetUI / LyricAlignmentProgressSheet 等）；
//    ③ 5 处遗漏改走统一入口（点名断言）+ 歌单独立窗口 scene 挂 .macGlassWindowScene() 且
//       所需环境（AppServices / PlayerEngine）装配在它之外；窗口列表走 .macSheetGlassListBackground()；
//    ④ 统一入口只委托既有实现（不重写配方）+ MacSheetGlass 窗内自去重键存在。
//
//  扫描前剥注释与字符串字面量（注释里的写法不算违规）；反向验证用真实代码行注入。
//

import Foundation
import Testing

enum MacGlassPresentationContract {
    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    enum ContractError: Error, CustomStringConvertible {
        case directoryUnreadable(String)
        case fileUnreadable(String)
        case projectUnreadable(String)
        case whitelistUnreadable(String)

        var description: String {
            switch self {
            case let .directoryUnreadable(path):
                return "契约扫描目录读不到（fail-closed）：\(path)"
            case let .fileUnreadable(path):
                return "契约扫描文件读不到（fail-closed）：\(path)"
            case let .projectUnreadable(path):
                return "工程文件读不到（fail-closed）：\(path)"
            case let .whitelistUnreadable(reason):
                return "Mac 白名单解析失败（fail-closed）：\(reason)"
            }
        }
    }

    static let macScanDirectory = "TingFi/Mac"
    static let unifiedEntryPath = "TingFi/Views/Shared/MacGlassPresentation.swift"
    static let macWhitelistTargetID = "B1A000000000000000000007"
    static let macRootPath = "TingFi/TingFiMacApp.swift"
    static let macSheetGlassPath = "TingFi/Mac/MacSheetGlass.swift"
    static let macSettingsGlassPath = "TingFi/Mac/MacSettingsWindowGlass.swift"
    static let playlistViewPath = "TingFi/Mac/MacPlaylistWindowView.swift"

    /// 具名白名单：仅统一入口定义文件之外还允许裸呈现 API 的 Mac 文件（路径 → 理由）。
    /// 目前为空——新增页面一律走统一入口。
    static let barePresentationWhitelist: [String: String] = [:]

    /// macOS 可达的共享呈现文件（点名）：改走统一入口，且至少这些已知遗漏点必须出现统一入口调用。
    static let requiredUnifiedSheetCallFiles = [
        "TingFi/Views/Shared/TrackSortPresetUI.swift",
        "TingFi/Views/Player/LyricAlignmentProgressSheet.swift",
        "TingFi/Mac/MacAlbumDetailSheet.swift",
        "TingFi/Mac/MacWebDAVSettingsView.swift",
        "TingFi/Mac/MacAlbumArtistViews.swift",
    ]
    static let requiredUnifiedPopoverCallFiles = [
        "TingFi/Mac/MacSyncView.swift",
    ]
    /// 任务点名的共享文件（含 iOS-only 的 AlbumMergeSettingsView）：必须可读且无裸呈现 API。
    static let namedSharedPresentationFiles = [
        "TingFi/Views/Shared/TrackSortPresetUI.swift",
        "TingFi/Views/Player/LyricAlignmentProgressSheet.swift",
        "TingFi/Views/Albums/AlbumMergeSettingsView.swift",
        "TingFi/Mac/MacAlbumDetailSheet.swift",
    ]

    // MARK: - 读取（fail-closed）

    static func read(_ relativePath: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ContractError.fileUnreadable(relativePath)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ContractError.fileUnreadable(relativePath)
        }
        return text
    }

    static func swiftFiles(under relativeDirectory: String) throws -> [String] {
        let directory = repositoryRoot.appendingPathComponent(relativeDirectory)
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw ContractError.directoryUnreadable(relativeDirectory)
        }
        let prefix = repositoryRoot.path + "/"
        var result: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            guard let isRegular = try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile,
                  isRegular else { continue }
            result.append(url.path.replacingOccurrences(of: prefix, with: ""))
        }
        return result.sorted()
    }

    // MARK: - 剥注释与字符串

    /// 去掉 // 行注释、/* */ 块注释与字符串字面量（保持换行，行号仍可定位）。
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

    // MARK: - 裸呈现 API 判定

    private static let barePresentationRegex = try! NSRegularExpression(
        pattern: #"\.(sheet|popover)\s*\("#
    )

    /// 代码（已剥注释/字符串）里裸 .sheet( / .popover( 的违规行（1-based 行号 + token）。空 = 通过。
    static func barePresentationViolations(in code: String) -> [String] {
        var violations: [String] = []
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        for (offset, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            let range = NSRange(line.startIndex ..< line.endIndex, in: line)
            guard let match = barePresentationRegex.firstMatch(in: line, range: range),
                  let tokenRange = Range(match.range, in: line) else { continue }
            violations.append("第 \(offset + 1) 行裸调用 \(line[tokenRange])——必须走统一入口 .macGlassSheet(…)/.macGlassPopover(…)")
        }
        return violations
    }

    // MARK: - Mac 白名单解析

    /// 从 project.pbxproj 文本解析 TingFiMac 白名单条目（相对 TingFi/ 的路径）。
    /// 解析失败返回 nil（调用方必须判红，fail-closed）。
    static func macWhitelistEntries(from pbxproj: String) -> [String]? {
        let marker = "isa = PBXFileSystemSynchronizedBuildFileExceptionSet;"
        let parts = pbxproj.components(separatedBy: marker)
        guard parts.count > 1 else { return nil }
        for part in parts.dropFirst() {
            guard let exceptionsRange = part.range(of: "membershipExceptions = ("),
                  let closeRange = part.range(of: ");", range: exceptionsRange.upperBound ..< part.endIndex) else {
                continue
            }
            let tail = part[closeRange.upperBound...]
            guard let targetRange = tail.range(of: "target = "),
                  let targetID = tail[targetRange.upperBound...].split(whereSeparator: { $0.isWhitespace }).first,
                  targetID == macWhitelistTargetID else {
                continue
            }
            let body = part[exceptionsRange.upperBound ..< closeRange.lowerBound]
            let entries: [String] = body.split(separator: "\n").compactMap { line in
                var item = line.trimmingCharacters(in: .whitespaces)
                if item.hasSuffix(",") { item.removeLast() }
                if item.count >= 2, item.hasPrefix("\""), item.hasSuffix("\"") {
                    item = String(item.dropFirst().dropLast())
                }
                return item.isEmpty ? nil : item
            }
            return entries
        }
        return nil
    }

    /// 共享（非 TingFi/Mac/）且 macOS 可达的 Swift 文件相对仓库根路径。
    static func sharedMacReachableFiles(whitelist: [String]) -> [String] {
        whitelist
            .filter { $0.hasSuffix(".swift") && !$0.hasPrefix("Mac/") }
            .map { "TingFi/" + $0 }
            .filter { FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent($0).path) }
            .sorted()
    }

    // MARK: - 守卫聚合（供测试直接调用；读不到即抛错）

    static func scanViolations() throws -> [String] {
        var violations: [String] = []

        // ① TingFi/Mac/** 禁止裸呈现 API
        let macFiles = try swiftFiles(under: macScanDirectory)
        guard macFiles.count > 50 else {
            throw ContractError.directoryUnreadable("\(macScanDirectory)（只扫到 \(macFiles.count) 个 swift 文件）")
        }
        for path in macFiles {
            if barePresentationWhitelist[path] != nil { continue }
            let code = stripCommentsAndStrings(try read(path))
            for violation in barePresentationViolations(in: code) {
                violations.append("\(path) \(violation)")
            }
        }

        // ② Mac 可达共享文件：只允许统一入口定义文件出现裸呈现 API
        let pbxprojPath = "TingFi.xcodeproj/project.pbxproj"
        let pbxprojURL = repositoryRoot.appendingPathComponent(pbxprojPath)
        guard let pbxproj = try? String(contentsOf: pbxprojURL, encoding: .utf8) else {
            throw ContractError.projectUnreadable(pbxprojPath)
        }
        guard let whitelist = macWhitelistEntries(from: pbxproj), whitelist.count > 100 else {
            throw ContractError.whitelistUnreadable("TingFiMac 白名单缺失或过小")
        }
        guard whitelist.contains("Views/Shared/MacGlassPresentation.swift") else {
            violations.append("统一入口 \(unifiedEntryPath) 不在 Mac 白名单（TingFiMac 编不到它）")
            return violations
        }
        let sharedFiles = sharedMacReachableFiles(whitelist: whitelist)
        guard sharedFiles.contains(unifiedEntryPath) else {
            violations.append("统一入口 \(unifiedEntryPath) 在 Mac 白名单但磁盘读不到")
            return violations
        }
        for path in sharedFiles where path != unifiedEntryPath {
            if barePresentationWhitelist[path] != nil { continue }
            let code = stripCommentsAndStrings(try read(path))
            for violation in barePresentationViolations(in: code) {
                violations.append("\(path) \(violation)（macOS 可达共享文件也必须走统一入口）")
            }
        }

        // ③ 点名：5 处遗漏 + 独立窗口
        for path in requiredUnifiedSheetCallFiles {
            let code = stripCommentsAndStrings(try read(path))
            if !code.contains(".macGlassSheet(") {
                violations.append("\(path) 未使用统一入口 .macGlassSheet(…)：该呈现点会漏毛玻璃")
            }
        }
        for path in requiredUnifiedPopoverCallFiles {
            let code = stripCommentsAndStrings(try read(path))
            if !code.contains(".macGlassPopover(") {
                violations.append("\(path) 未使用统一入口 .macGlassPopover(…)：该呈现点会漏毛玻璃")
            }
        }
        for path in namedSharedPresentationFiles {
            let code = stripCommentsAndStrings(try read(path))
            for violation in barePresentationViolations(in: code) {
                violations.append("\(path) \(violation)")
            }
        }

        // ④ 歌单独立窗口 scene
        let appSource = stripCommentsAndStrings(try read(macRootPath))
        if let idRange = appSource.range(of: "id: MacPlaylistWindowRules.windowID") {
            let sliceEnd = appSource.range(of: ".defaultSize(width: 720", range: idRange.upperBound ..< appSource.endIndex)
            let block = appSource[idRange.lowerBound ..< (sliceEnd?.lowerBound ?? appSource.endIndex)]
            if !block.contains("MacPlaylistWindowScene(slug: playlistSlug") {
                violations.append("\(macRootPath) 歌单窗口 scene 未挂 MacPlaylistWindowScene（scene 玻璃 / 环境装配入口）")
            }
        } else {
            violations.append("\(macRootPath) 找不到歌单窗口 scene（id: MacPlaylistWindowRules.windowID；fail-closed）")
        }
        let playlistView = stripCommentsAndStrings(try read(playlistViewPath))
        if !playlistView.contains("struct MacPlaylistWindowScene") {
            violations.append("\(playlistViewPath) 缺少歌单窗口 scene 根 MacPlaylistWindowScene（fail-closed）")
        }
        for token in [".macGlassWindowScene()", ".environment(AppServices.live)", ".environment(PlayerEngine.shared)"] where !playlistView.contains(token) {
            violations.append("\(playlistViewPath) 歌单窗口 scene 根缺少 \(token)（窗口玻璃需要统一入口 + 显式环境装配）")
        }
        if let glassRange = playlistView.range(of: ".macGlassWindowScene()"),
           let appServicesRange = playlistView.range(of: ".environment(AppServices.live)"),
           glassRange.lowerBound > appServicesRange.lowerBound {
            violations.append("歌单窗口 scene 的 .macGlassWindowScene() 必须排在 .environment(AppServices.live) 之内（链条更早），否则读不到环境")
        }
        if let glassRange = playlistView.range(of: ".macGlassWindowScene()"),
           let engineRange = playlistView.range(of: ".environment(PlayerEngine.shared)"),
           glassRange.lowerBound > engineRange.lowerBound {
            violations.append("歌单窗口 scene 的 .macGlassWindowScene() 必须排在 .environment(PlayerEngine.shared) 之内（链条更早），否则读不到环境")
        }
        if !playlistView.contains(".macSheetGlassListBackground()") {
            violations.append("\(playlistViewPath) 列表未挂 .macSheetGlassListBackground()：整窗玻璃下 List 系统底会盖住封面模糊")
        }

        // ⑤ 统一入口只委托既有实现（不重写配方 / 判据）+ 自去重
        let unifiedEntry = stripCommentsAndStrings(try read(unifiedEntryPath))
        for token in ["func macGlassSheet<", "func macGlassPopover<", "macSettingsGlassScene()", "MacSheetGlass(isPresentationRoot: true)"] where !unifiedEntry.contains(token) {
            violations.append("\(unifiedEntryPath) 缺少 \(token)：统一入口必须委托既有玻璃实现")
        }
        for forbidden in ["ArtworkBlurBackground(", "MacWindowGlass("] where unifiedEntry.contains(forbidden) {
            violations.append("\(unifiedEntryPath) 出现了 \(forbidden)：禁止在呈现入口重写玻璃配方，必须复用既有实现")
        }
        let sheetGlass = stripCommentsAndStrings(try read(macSheetGlassPath))
        for token in ["macSheetGlassActive", "isPresentationRoot || !sheetSceneActive", "func macGlassWindowScene()", "MacSettingsGlassScene()"] where !sheetGlass.contains(token) {
            violations.append("\(macSheetGlassPath) 缺少 \(token)：窗内自去重 / 独立窗口统一入口缺失")
        }
        let settingsGlass = stripCommentsAndStrings(try read(macSettingsGlassPath))
        for token in ["MacWindowGlass(", "GlassArtworkSeed.resolve", "PlayerGlassBackground.isActive", "MacSettingsWindowGlass("] where !settingsGlass.contains(token) {
            violations.append("\(macSettingsGlassPath) 缺少 \(token)：独立窗口复用的设置窗配方被改路")
        }

        return violations
    }
}

@Suite("macOS 毛玻璃呈现层统一契约")
struct MacGlassPresentationContractTests {
    @Test("TingFi/Mac 与 macOS 可达共享文件不得裸调 .sheet / .popover；5 处遗漏 + 歌单窗口走统一入口")
    func presentationPointsUseUnifiedEntry() throws {
        let violations = try MacGlassPresentationContract.scanViolations()
        #expect(violations.isEmpty, "\(violations.prefix(20).joined(separator: "\n"))")
    }

    @Test("裸呈现 API 判定自证：真实调用必红，统一入口 / 注释 / 字符串不误报")
    func barePresentationDetectorWorks() {
        typealias Contract = MacGlassPresentationContract
        #expect(!Contract.barePresentationViolations(in: "Text(\"x\").sheet(isPresented: $x) { EmptyView() }").isEmpty)
        #expect(!Contract.barePresentationViolations(in: "button.popover(isPresented: $x, arrowEdge: .bottom) { EmptyView() }").isEmpty)
        #expect(Contract.barePresentationViolations(in: "Text(\"x\").macGlassSheet(isPresented: $x) { EmptyView() }").isEmpty)
        #expect(Contract.barePresentationViolations(in: "Text(\"x\").macGlassPopover(isPresented: $x) { EmptyView() }").isEmpty)

        let strippedComment = Contract.stripCommentsAndStrings("// view.sheet(isPresented: $x)\nlet a = 1")
        #expect(Contract.barePresentationViolations(in: strippedComment).isEmpty)
        let strippedBlock = Contract.stripCommentsAndStrings("/* view.popover(isPresented: $x) */\nlet a = 1")
        #expect(Contract.barePresentationViolations(in: strippedBlock).isEmpty)
        let strippedString = Contract.stripCommentsAndStrings("let s = \"view.sheet(isPresented: $x)\"")
        #expect(Contract.barePresentationViolations(in: strippedString).isEmpty)
        let mixed = Contract.stripCommentsAndStrings("let a = 1 // note\nview.sheet(isPresented: $x) {}")
        #expect(!Contract.barePresentationViolations(in: mixed).isEmpty)
    }

    @Test("Mac 白名单解析 fail-closed")
    func whitelistParsingFailsClosed() {
        typealias Contract = MacGlassPresentationContract
        #expect(Contract.macWhitelistEntries(from: "garbage") == nil)
        let valid = """
        something = {
            isa = PBXFileSystemSynchronizedBuildFileExceptionSet;
            membershipExceptions = (
                Views/Shared/MacGlassPresentation.swift,
                "Views/Shared/TrackSortPresetUI.swift",
            );
            target = B1A000000000000000000007 /* TingFiMac */;
        };
        """
        let entries = Contract.macWhitelistEntries(from: valid)
        #expect(entries == ["Views/Shared/MacGlassPresentation.swift", "Views/Shared/TrackSortPresetUI.swift"])
    }
}
