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
//       组合根（TingFiMacApp.swift）内由 AccentInjector 包裹并显式装配 AppServices / PlayerEngine；
//       窗口列表走 .macSheetGlassListBackground()；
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

        // ④ 歌单独立窗口 scene：环境装配在组合根，view 文件只做 slug → 内容 + 整窗玻璃入口
        let appSource = stripCommentsAndStrings(try read(macRootPath))
        if let idRange = appSource.range(of: "id: MacPlaylistWindowRules.windowID") {
            let sliceEnd = appSource.range(of: ".defaultSize(width: 720", range: idRange.upperBound ..< appSource.endIndex)
            let block = appSource[idRange.lowerBound ..< (sliceEnd?.lowerBound ?? appSource.endIndex)]
            if !block.contains("MacPlaylistWindowScene(slug: playlistSlug") {
                violations.append("\(macRootPath) 歌单窗口 scene 未挂 MacPlaylistWindowScene（scene 玻璃 / 环境装配入口）")
            }
            if !block.contains("AccentInjector {") {
                violations.append("\(macRootPath) 歌单窗口 scene 缺少 AccentInjector（独立场景根必须注入强调色）")
            }
            if let injectorRange = block.range(of: "AccentInjector {"),
               let sceneRange = block.range(of: "MacPlaylistWindowScene(slug: playlistSlug"),
               sceneRange.lowerBound < injectorRange.upperBound {
                violations.append("\(macRootPath) 歌单窗口 scene 必须由 AccentInjector 包裹")
            }
            for token in [".environment(AppServices.live)", ".environment(PlayerEngine.shared)"] where !block.contains(token) {
                violations.append("\(macRootPath) 歌单窗口 scene 缺少 \(token)（独立场景不继承主窗环境）")
            }
        } else {
            violations.append("\(macRootPath) 找不到歌单窗口 scene（id: MacPlaylistWindowRules.windowID；fail-closed）")
        }
        let playlistView = stripCommentsAndStrings(try read(playlistViewPath))
        if !playlistView.contains("struct MacPlaylistWindowScene") {
            violations.append("\(playlistViewPath) 缺少歌单窗口 scene 根 MacPlaylistWindowScene（fail-closed）")
        }
        if !playlistView.contains(".macGlassWindowScene()") {
            violations.append("\(playlistViewPath) 歌单窗口 scene 根缺少 .macGlassWindowScene()（窗口玻璃需要统一入口）")
        }
        if playlistView.contains(".shared") {
            violations.append("\(playlistViewPath) 视图层不得直连 .shared（环境装配留在组合根）")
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
        // 设置窗谱系同时用作设置窗内 sheet 的内容根：不清 presentation 背景时 sheet 默认不透明底会盖住玻璃（纯白）
        if !settingsGlass.contains(".presentationBackground(") {
            violations.append("\(macSettingsGlassPath) 缺少 .presentationBackground(…)：设置窗谱系 sheet 的不透明底会盖住毛玻璃")
        }

        // ⑥ 输入框必须走统一入口（单行 TextField/SecureField + 多行 TextEditor）
        violations.append(contentsOf: whitelistHealthProblems(fieldInputWhitelist))
        let inputScanPaths = macFiles + sharedFiles
        for path in inputScanPaths {
            if fieldInputWhitelist[path] != nil { continue }
            let code = stripCommentsAndStrings(try read(path))
            for site in fieldInputViolations(in: code) {
                violations.append("\(path):\(site.line) 裸 \(site.kind)(…) 未挂统一输入入口 .macSettingsGlassField(…)/.macSettingsGlassTextEditor(…)")
            }
        }
        // ⑦ List / Form / Table 必须挂让路修饰器（主窗 / 设置窗 / 跨端入口三选一）
        violations.append(contentsOf: whitelistHealthProblems(listBackgroundWhitelist))
        for path in inputScanPaths {
            if listBackgroundWhitelist[path] != nil { continue }
            let code = stripCommentsAndStrings(try read(path))
            for site in listBackgroundViolations(in: code) {
                violations.append("\(path):\(site.line) \(site.kind) 未挂让路修饰器 .macGlassListBackground()/.macSettingsGlassListBackground()/.macSheetGlassListBackground()")
            }
        }

        return violations
    }

    // MARK: - 输入框 / 列表让路统一入口守卫（纯 Foundation 判定）

    /// 统一输入入口 token（单行 / 多行；含 .modifier(...) 前缀写法）。
    static let unifiedFieldTokens = [
        ".macSettingsGlassField(",
        ".macSettingsGlassTextEditor(",
        "MacSettingsGlassField()",
        "MacSettingsGlassTextEditor()",
    ]
    /// 列表 / 表单底让路 token（主窗 / 设置窗 / 跨端入口）。
    static let unifiedListBackgroundTokens = [
        ".macGlassListBackground(",
        ".macSettingsGlassListBackground(",
        ".macSheetGlassListBackground(",
    ]

    /// 具名白名单（路径 → 理由）：仅任务已核对的豁免项。
    static let fieldInputWhitelist: [String: String] = [
        "TingFi/Mac/MacAlbumArtistViews.swift": "系统 .alert 内 TextField（系统弹窗自带样式，装饰器无效）",
        "TingFi/Mac/MacLibraryView+Sidebar.swift": "系统 .alert 内 TextField（系统弹窗自带样式，装饰器无效）",
        "TingFi/Mac/MacTrackContextMenu.swift": "系统 .alert 内 TextField（系统弹窗自带样式，装饰器无效）",
        "TingFi/Mac/MacPlaylistDetailSheet.swift": "系统 .alert 内 TextField（系统弹窗自带样式，装饰器无效）",
        "TingFi/Mac/MacSearchView.swift": "自绘搜索框 MacSearchField（自绘 capsule 底，保持现状）",
        "TingFi/Mac/MacSearchAnythingLayer.swift": "⌘K 浮层搜索框（自绘底，保持现状）",
    ]

    /// List / Form 让路白名单：仅确实不参与 macOS 毛玻璃的项。
    static let listBackgroundWhitelist: [String: String] = [
        "TingFi/Views/Utility/Settings/ReplayGainSettingsView.swift": "Form 位于 #if os(iOS) 分支（macOS 不编译；iOS 走 artworkGlassGroupedList）",
    ]

    /// 白名单 fail-closed 体检：理由非空 + 路径在磁盘上可读。
    static func whitelistHealthProblems(_ whitelist: [String: String]) -> [String] {
        var problems: [String] = []
        for (path, reason) in whitelist {
            if reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("白名单 \(path) 缺少理由（fail-closed）")
            }
            if !FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent(path).path) {
                problems.append("白名单 \(path) 指向的文件不存在（fail-closed）")
            }
        }
        return problems
    }

    struct CallSite {
        let line: Int
        let kind: String
        let chain: String
    }

    static func isIdentifierChar(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    /// 从 open 处的开括号找配对的闭括号（只数同类括号；字符串 / 注释已剥）。
    static func matchingClose(_ chars: [Character], open: Int, openChar: Character, closeChar: Character) -> Int? {
        var depth = 0
        var index = open
        while index < chars.count {
            if chars[index] == openChar {
                depth += 1
            } else if chars[index] == closeChar {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }

    /// 跳过空白与条件编译指令行（#if / #else / #endif 不算语句终止）。
    static func skippingTrivia(_ chars: [Character], from start: Int) -> Int {
        var index = start
        while index < chars.count {
            let character = chars[index]
            if character == " " || character == "\t" || character == "\n" || character == "\r" {
                index += 1
                continue
            }
            if character == "#" {
                while index < chars.count, chars[index] != "\n" { index += 1 }
                continue
            }
            break
        }
        return index
    }

    /// 从 start 起收集调用后的修饰器链（只含 .name(...) 片段，不含尾随闭包体）。
    static func modifierChain(_ chars: [Character], from start: Int) -> String {
        var index = start
        var pieces: [String] = []
        while true {
            index = skippingTrivia(chars, from: index)
            guard index < chars.count, chars[index] == "." else { break }
            var end = index + 1
            while end < chars.count, isIdentifierChar(chars[end]) { end += 1 }
            guard end > index + 1 else { break }
            if end < chars.count, chars[end] == "(",
               let close = matchingClose(chars, open: end, openChar: "(", closeChar: ")") {
                end = close + 1
            }
            pieces.append(String(chars[index ..< end]))
            // 尾随闭包（含多尾随闭包 label: { }）：跳过、不进链文本（防止内部嵌套容器的让路误算到外层）
            while true {
                let next = skippingTrivia(chars, from: end)
                guard next < chars.count else { break }
                if chars[next] == "{",
                   let close = matchingClose(chars, open: next, openChar: "{", closeChar: "}") {
                    end = close + 1
                    continue
                }
                var labelEnd = next
                while labelEnd < chars.count, isIdentifierChar(chars[labelEnd]) { labelEnd += 1 }
                if labelEnd > next {
                    var colon = skippingTrivia(chars, from: labelEnd)
                    if colon < chars.count, chars[colon] == ":" {
                        colon = skippingTrivia(chars, from: colon + 1)
                        if colon < chars.count, chars[colon] == "{",
                           let close = matchingClose(chars, open: colon, openChar: "{", closeChar: "}") {
                            end = close + 1
                            continue
                        }
                    }
                }
                break
            }
            index = end
        }
        return pieces.joined(separator: " ")
    }

    /// 找调用点（Name( 或 Name { ... }）及其修饰器链；会继续深入内容块找嵌套调用点。
    static func callSites(in code: String, names: [String], allowBrace: Bool) -> [CallSite] {
        let chars = Array(code)
        var lineStarts: [Int] = [0]
        for (offset, character) in chars.enumerated() where character == "\n" {
            lineStarts.append(offset + 1)
        }
        func line(of offset: Int) -> Int {
            var low = 0
            var high = lineStarts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if lineStarts[mid] <= offset {
                    low = mid
                } else {
                    high = mid - 1
                }
            }
            return low + 1
        }
        var sites: [CallSite] = []
        var index = 0
        while index < chars.count {
            var matchedName: String?
            for name in names {
                let nameChars = Array(name)
                guard index + nameChars.count <= chars.count else { continue }
                guard Array(chars[index ..< (index + nameChars.count)]) == nameChars else { continue }
                if index > 0, isIdentifierChar(chars[index - 1]) { continue }
                matchedName = name
                break
            }
            guard let name = matchedName else {
                index += 1
                continue
            }
            let afterName = index + name.count
            var delimiter = afterName
            while delimiter < chars.count, chars[delimiter] == " " || chars[delimiter] == "\t" { delimiter += 1 }
            guard delimiter < chars.count,
                  chars[delimiter] == "(" || (allowBrace && chars[delimiter] == "{") else {
                index = afterName
                continue
            }
            let openChar = chars[delimiter]
            let closeChar: Character = openChar == "(" ? ")" : "}"
            guard var close = matchingClose(chars, open: delimiter, openChar: openChar, closeChar: closeChar) else {
                index = afterName
                continue
            }
            if openChar == "(" {
                let trailing = skippingTrivia(chars, from: close + 1)
                if trailing < chars.count, chars[trailing] == "{",
                   let braceClose = matchingClose(chars, open: trailing, openChar: "{", closeChar: "}") {
                    close = braceClose
                }
            }
            let chain = modifierChain(chars, from: close + 1)
            sites.append(CallSite(line: line(of: index), kind: name, chain: chain))
            index = afterName
        }
        return sites
    }

    /// 抹掉 #Preview 块（预览不是生产 UI，不参与守卫；保持换行以保留行号）。
    static func blankPreviewBlocks(_ code: String) -> String {
        var chars = Array(code)
        let count = chars.count
        var index = 0
        while index < count {
            if chars[index] == "#", index + 8 <= count, String(chars[index ..< (index + 8)]) == "#Preview" {
                var brace = index
                while brace < count, chars[brace] != "{" { brace += 1 }
                if brace < count, let close = matchingClose(chars, open: brace, openChar: "{", closeChar: "}") {
                    for offset in index ... close where chars[offset] != "\n" {
                        chars[offset] = " "
                    }
                    index = close + 1
                    continue
                }
            }
            index += 1
        }
        return String(chars)
    }

    static let fieldCallNames = ["TextEditor", "SecureField", "TextField"]
    static let containerCallNames = ["Table", "Form", "List"]

    /// 已剥注释/字符串的代码里，裸输入框调用点（修饰器链缺统一入口）。
    static func fieldInputViolations(in code: String) -> [CallSite] {
        callSites(in: blankPreviewBlocks(code), names: fieldCallNames, allowBrace: false)
            .filter { site in !unifiedFieldTokens.contains(where: { site.chain.contains($0) }) }
    }

    /// 已剥注释/字符串的代码里，裸 List / Form / Table 调用点（修饰器链缺让路入口）。
    static func listBackgroundViolations(in code: String) -> [CallSite] {
        callSites(in: blankPreviewBlocks(code), names: containerCallNames, allowBrace: true)
            .filter { site in !unifiedListBackgroundTokens.contains(where: { site.chain.contains($0) }) }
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

    @Test("输入框统一入口判定自证：裸 TextField / SecureField / TextEditor 必红，挂入口 / 注释 / 字符串不误报")
    func fieldInputDetectorWorks() {
        typealias Contract = MacGlassPresentationContract
        #expect(!Contract.fieldInputViolations(in: "TextField(\"x\", text: $t)\n").isEmpty)
        #expect(!Contract.fieldInputViolations(in: "SecureField(\"p\", text: $p)\nButton(\"go\") {}\n").isEmpty)
        #expect(!Contract.fieldInputViolations(in: "TextEditor(text: $t)\n.font(.body)\n").isEmpty)
        #expect(Contract.fieldInputViolations(in: "TextField(\"x\", text: $t)\n    .macSettingsGlassField()\n").isEmpty)
        #expect(Contract.fieldInputViolations(in: "SecureField(\"p\", text: $p)\n    .macSettingsGlassField()\n").isEmpty)
        #expect(Contract.fieldInputViolations(in: "TextEditor(text: $t)\n    .macSettingsGlassTextEditor()\n").isEmpty)
        #expect(Contract.fieldInputViolations(in: "TextField(\"x\", text: $t)\n    .modifier(MacSettingsGlassField())\n").isEmpty)
        #expect(Contract.fieldInputViolations(in: "TextEditor(text: $t)\n    .modifier(MacSettingsGlassTextEditor())\n").isEmpty)
        #expect(Contract.fieldInputViolations(in: "TextField(\n    \"x\",\n    text: $t\n)\n.macSettingsGlassField()\n").isEmpty)
        // 同一文件多处：一处挂了另一处裸 → 只报那处
        let mixed = "TextField(\"a\", text: $a).macSettingsGlassField()\nTextField(\"b\", text: $b)\n"
        let mixedViolations = Contract.fieldInputViolations(in: mixed)
        #expect(mixedViolations.count == 1)
        #expect(mixedViolations.first?.line == 2)
        // 注释 / 字符串里的写法不算违规
        let commented = Contract.stripCommentsAndStrings("// TextField(\"x\", text: $t)\nlet a = 1")
        #expect(Contract.fieldInputViolations(in: commented).isEmpty)
        let inString = Contract.stripCommentsAndStrings("let s = \"TextField(text: $t)\"")
        #expect(Contract.fieldInputViolations(in: inString).isEmpty)
        // 尾随闭包里的 .macSettingsGlassField 不能替外层 TextField 顶包
        let sibling = "TextField(\"x\", text: $t)\n.sheet(isPresented: $s) {\n    Text(\"y\").macSettingsGlassField()\n}\n"
        #expect(!Contract.fieldInputViolations(in: sibling).isEmpty)
    }

    @Test("List / Form / Table 让路判定自证：裸容器必红，挂让路 / 注释 / 字符串 / #Preview 不误报")
    func listBackgroundDetectorWorks() {
        typealias Contract = MacGlassPresentationContract
        #expect(!Contract.listBackgroundViolations(in: "Form {\n    Text(\"x\")\n}\n.formStyle(.grouped)\n").isEmpty)
        #expect(!Contract.listBackgroundViolations(in: "List {\n    Text(\"x\")\n}\n").isEmpty)
        #expect(!Contract.listBackgroundViolations(in: "List(items) { item in\n    Text(item)\n}\n").isEmpty)
        #expect(!Contract.listBackgroundViolations(in: "Table(rows, selection: $sel) {\n    TableColumn(\"a\") { row in Text(row) }\n}\n").isEmpty)
        #expect(Contract.listBackgroundViolations(in: "Form {\n    Text(\"x\")\n}\n.formStyle(.grouped)\n.macSettingsGlassListBackground()\n").isEmpty)
        #expect(Contract.listBackgroundViolations(in: "List {\n    Text(\"x\")\n}\n.macGlassListBackground()\n").isEmpty)
        #expect(Contract.listBackgroundViolations(in: "List(items) { item in\n    Text(item)\n}\n.macSheetGlassListBackground()\n").isEmpty)
        #expect(Contract.listBackgroundViolations(in: "List(selection: $sel) { row in\n    Text(row)\n}\n.listStyle(.inset)\n.macSheetGlassListBackground()\n").isEmpty)
        // 尾随闭包里的嵌套 List 让路不算外层：外层 Form 裸必须报
        let nested = "Form {\n    Text(\"x\")\n}\n.sheet(isPresented: $s) {\n    List {\n        Text(\"y\")\n    }\n    .macGlassListBackground()\n}\n"
        #expect(Contract.listBackgroundViolations(in: nested).count == 1)
        // #Preview 内的容器不参与生产契约
        let preview = "#Preview(\"设备页\") {\n    Form {\n        Text(\"x\")\n    }\n    .formStyle(.grouped)\n}\n"
        #expect(Contract.listBackgroundViolations(in: preview).isEmpty)
        // 注释 / 字符串里的写法不算违规
        let commented = Contract.stripCommentsAndStrings("// List { Text(\"x\") }\nlet a = 1")
        #expect(Contract.listBackgroundViolations(in: commented).isEmpty)
        let inString = Contract.stripCommentsAndStrings("let s = \"Form(text: x)\"")
        #expect(Contract.listBackgroundViolations(in: inString).isEmpty)
    }

    @Test("输入框 / 列表让路白名单 fail-closed：缺理由或文件不存在即红")
    func fieldAndListWhitelistFailsClosed() {
        typealias Contract = MacGlassPresentationContract
        #expect(Contract.fieldInputWhitelist.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(Contract.listBackgroundWhitelist.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(Contract.whitelistHealthProblems(Contract.fieldInputWhitelist).isEmpty)
        #expect(Contract.whitelistHealthProblems(Contract.listBackgroundWhitelist).isEmpty)
        #expect(!Contract.whitelistHealthProblems(["No/Such/File.swift": "reason"]).isEmpty)
        #expect(!Contract.whitelistHealthProblems(["TingFi/Views/Shared/MacGlassPresentation.swift": "   "]).isEmpty)
    }
}
