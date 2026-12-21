//
//  MacFormSpecContractTests.swift
//  TingFiMacTests
//
//  macOS 表单规范的**形状契约**（规范正本：docs/mac-form-spec.md）。
//
//  为什么是纯文本契约：带 label 的 TextField / SecureField 直接挂 .macSettingsGlassField()
//  会把标签包进圆角框里（添加服务器 sheet 的名称/用户名/密码、全仓 ~20 处同款）；
//  把示例地址当 label 则让「服务器地址」标签消失。配方与行组件已经唯一（MacFormRow +
//  MacSettingsGlassField），只能靠形状守卫锁死。
//
//  守卫（全部 fail-closed：仓库根 / 文件 / 工程文件读不到 = 红）：
//    ① TingFi/Mac/** 与 Mac 白名单里 macOS 可达的共享文件（只检查 macOS 生效分支）：
//       禁止带非空 label 的 TextField / SecureField 直接挂 .macSettingsGlassField()；
//       禁止把示例 URL（http:// / https:// 字面量）当 label；
//    ② WebDAVServerEditorView 的 macOS 分支用 MacFormRow + prompt 示例地址，
//       且 macOS 分支不再出现 navigationTitle / NavigationStack；
//    ③ 迁移过的文件都走 MacFormRow 或规范允许的紧凑字段写法（空 title + prompt +
//       accessibilityLabel）/ 多行 TextEditor + macSettingsGlassTextEditor；
//    ④ 反例自证：合成带 label 的 TextField + glass 片段必红；空 title、iOS 分支、
//       注释与字符串里的写法不误报；行号可定位。
//
//  扫描前剥注释与字符串（复用 MacGlassPresentationContract.stripCommentsAndStrings，
//  保持长度与换行 ⇒ 行号可定位）；label 是否为空用同位置的原文判断。
//

import Foundation
import Testing

struct MacFormSpecViolation: CustomStringConvertible {
    let line: Int
    let message: String

    var description: String {
        "第 \(line) 行：\(message)"
    }
}

enum MacFormSpecContract {
    typealias Glass = MacGlassPresentationContract

    static let rowComponentPath = "TingFi/Mac/MacFormRow.swift"
    static let webDAVEditorPath = "TingFi/Views/OnlineLibrary/WebDAVServerEditorView.swift"
    static let multiLineEditorPath = "TingFi/Views/Shared/LyricsDraftSheet.swift"
    static let exampleServerURL = "http://192.168.1.100:8081"

    /// 有 Form 行、必须走 MacFormRow 的文件（含共享文件的 macOS 分支）。
    static let formRowFiles = [
        "TingFi/Mac/MacOnlineSettingsView.swift",
        "TingFi/Mac/MacSmartPlaylistRuleViews.swift",
        "TingFi/Mac/MacScrapeSettingsView.swift",
        "TingFi/Mac/MacEQImportView.swift",
        "TingFi/Mac/MacManualEQEditorView.swift",
        "TingFi/Mac/MacTagEditorView+CoverForm.swift",
        "TingFi/Views/OnlineLibrary/WebDAVServerEditorView.swift",
    ]

    /// 紧凑字段（搜索栏 / 与按钮并排）：空 title + prompt + accessibilityLabel。
    static let compactFieldFiles = [
        "TingFi/Mac/MacRecommendationSettingsView.swift",
        "TingFi/Mac/MacLyricsSearchView.swift",
        "TingFi/Mac/MacOnlineSearchView.swift",
        "TingFi/Mac/MacSyncView+Content.swift",
        "TingFi/Views/Shared/TrackSortPresetUI.swift",
    ]

    static let fieldNames: Set<String> = ["TextField", "SecureField"]

    // MARK: - 平台分支过滤（只保留 macOS 生效行；行号不变）

    private struct ConditionalFrame {
        let parentActive: Bool
        let isMacOS: Bool
        let isIOS: Bool
        var inElse = false

        var isActive: Bool {
            guard parentActive else { return false }
            if isMacOS { return !inElse }
            if isIOS { return inElse }
            return true
        }
    }

    /// 按 `#if os(macOS)` / `#if os(iOS)` / `#else` / `#endif` 过滤，非 macOS 生效行替换为空行（保持行数）。
    /// 其它条件（如 `#if DEBUG`）保守两边都保留。
    static func macOSActiveSource(_ source: String) -> String {
        var frames: [ConditionalFrame] = []
        var output: [String] = []
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parentActive = frames.last?.isActive ?? true
            if trimmed.hasPrefix("#if") {
                let body = trimmed.dropFirst(3)
                frames.append(
                    ConditionalFrame(
                        parentActive: parentActive,
                        isMacOS: body.contains("os(macOS)"),
                        isIOS: body.contains("os(iOS)")
                    )
                )
                output.append("")
            } else if trimmed.hasPrefix("#elseif") {
                if var frame = frames.popLast() {
                    frame.inElse.toggle()
                    frames.append(frame)
                }
                output.append("")
            } else if trimmed == "#else" {
                if var frame = frames.popLast() {
                    frame.inElse.toggle()
                    frames.append(frame)
                }
                output.append("")
            } else if trimmed == "#endif" {
                frames.removeLast()
                output.append("")
            } else {
                output.append(parentActive ? String(line) : "")
            }
        }
        return output.joined(separator: "\n")
    }

    // MARK: - 字段调用点扫描

    static func lineStarts(_ chars: [Character]) -> [Int] {
        var starts: [Int] = [0]
        for (offset, character) in chars.enumerated() where character == "\n" {
            starts.append(offset + 1)
        }
        return starts
    }

    static func lineNumber(of offset: Int, starts: [Int]) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low + 1
    }

    /// 第一个顶层逗号的偏移（字符串 / 注释已在 skeleton 里抹平）；没有逗号返回 nil。
    static func firstTopLevelComma(_ chars: [Character], open: Int, close: Int) -> Int? {
        var depth = 0
        var index = open + 1
        while index < close {
            let character = chars[index]
            if character == "(" || character == "[" || character == "{" {
                depth += 1
            } else if character == ")" || character == "]" || character == "}" {
                depth -= 1
            } else if character == ",", depth == 0 {
                return index
            }
            index += 1
        }
        return nil
    }

    /// 第一个实参是否为非空 label（空 title 才合规）。
    static func firstArgumentIsNonEmptyLabel(_ activeChars: [Character], open: Int, close: Int) -> Bool {
        let raw = String(activeChars[open ..< close]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return false }
        guard raw.hasPrefix("\"") else { return true }
        // 解析字面量内容（处理转义）
        let chars = Array(raw)
        var index = 1
        var content = ""
        var escaping = false
        while index < chars.count {
            let character = chars[index]
            if escaping {
                content.append(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else if character == "\"" {
                break
            } else {
                content.append(character)
            }
            index += 1
        }
        return !content.isEmpty
    }

    /// 第一个实参是否是 http(s) 示例地址字面量。
    static func firstArgumentIsExampleURL(_ activeChars: [Character], open: Int, close: Int) -> Bool {
        let raw = String(activeChars[open ..< close]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return raw.hasPrefix("\"http://") || raw.hasPrefix("\"https://")
    }

    /// 已给（已做 macOS 分支过滤的）源码里的违规字段调用点。
    static func labeledGlassFieldViolations(in source: String) -> [MacFormSpecViolation] {
        let active = macOSActiveSource(source)
        let skeleton = Glass.blankPreviewBlocks(Glass.stripCommentsAndStrings(active))
        let activeChars = Array(active)
        let skelChars = Array(skeleton)
        guard activeChars.count == skelChars.count else {
            return [MacFormSpecViolation(line: 1, message: "注释/字符串剥离后长度变化，判据无法定位（fail-closed）")]
        }
        let starts = lineStarts(skelChars)
        var violations: [MacFormSpecViolation] = []
        var index = 0
        while index < skelChars.count {
            guard Glass.isIdentifierChar(skelChars[index]),
                  index == 0 || !Glass.isIdentifierChar(skelChars[index - 1]) else {
                index += 1
                continue
            }
            var end = index
            while end < skelChars.count, Glass.isIdentifierChar(skelChars[end]) { end += 1 }
            let name = String(skelChars[index ..< end])
            guard fieldNames.contains(name) else {
                index = end
                continue
            }
            var delimiter = end
            while delimiter < skelChars.count, skelChars[delimiter] == " " || skelChars[delimiter] == "\t" { delimiter += 1 }
            guard delimiter < skelChars.count, skelChars[delimiter] == "(",
                  let close = Glass.matchingClose(skelChars, open: delimiter, openChar: "(", closeChar: ")") else {
                index = end
                continue
            }
            let line = lineNumber(of: index, starts: starts)
            let chain = Glass.modifierChain(skelChars, from: close + 1)
            let hasGlassField = chain.contains(".macSettingsGlassField(")
            let labelComma = firstTopLevelComma(skelChars, open: delimiter, close: close) ?? close
            if firstArgumentIsExampleURL(activeChars, open: delimiter + 1, close: labelComma) {
                violations.append(
                    MacFormSpecViolation(
                        line: line,
                        message: "\(name) 把 http(s) 示例地址当成了 label——示例只允许放 prompt:"
                    )
                )
            } else if hasGlassField, firstArgumentIsNonEmptyLabel(activeChars, open: delimiter + 1, close: labelComma) {
                violations.append(
                    MacFormSpecViolation(
                        line: line,
                        message: "带非空 label 的 \(name)(…) 直接挂 .macSettingsGlassField()——macOS 必须空 title + MacFormRow（或紧凑字段）"
                    )
                )
            }
            index = end
        }
        return violations
    }

    // MARK: - 扫描清单（fail-closed 读取）

    static func scanPaths() throws -> [String] {
        let macFiles = try Glass.swiftFiles(under: "TingFi/Mac")
        guard macFiles.count > 50 else {
            throw Glass.ContractError.directoryUnreadable("TingFi/Mac（只扫到 \(macFiles.count) 个 swift 文件）")
        }
        let pbxprojURL = Glass.repositoryRoot.appendingPathComponent("TingFi.xcodeproj/project.pbxproj")
        guard let pbxproj = try? String(contentsOf: pbxprojURL, encoding: .utf8) else {
            throw Glass.ContractError.projectUnreadable("TingFi.xcodeproj/project.pbxproj")
        }
        guard let whitelist = Glass.macWhitelistEntries(from: pbxproj), whitelist.count > 100 else {
            throw Glass.ContractError.whitelistUnreadable("TingFiMac 白名单缺失或过小")
        }
        let sharedFiles = Glass.sharedMacReachableFiles(whitelist: whitelist)
        guard !sharedFiles.isEmpty else {
            throw Glass.ContractError.whitelistUnreadable("TingFiMac 白名单里没有共享 swift 文件")
        }
        return Array(Set(macFiles + sharedFiles)).sorted()
    }

    static func scanViolations() throws -> [MacFormSpecViolation] {
        var violations: [MacFormSpecViolation] = []
        let paths = try scanPaths()
        guard paths.contains(webDAVEditorPath) else {
            throw Glass.ContractError.whitelistUnreadable("TingFiMac 白名单缺少 \(webDAVEditorPath)")
        }
        for path in paths {
            let source = try Glass.read(path)
            for violation in labeledGlassFieldViolations(in: source) {
                violations.append(
                    MacFormSpecViolation(line: violation.line, message: "\(path) \(violation.message)")
                )
            }
        }
        return violations
    }

    static func macFormRowRegistered() throws -> Bool {
        let pbxprojURL = Glass.repositoryRoot.appendingPathComponent("TingFi.xcodeproj/project.pbxproj")
        guard let pbxproj = try? String(contentsOf: pbxprojURL, encoding: .utf8) else {
            throw Glass.ContractError.projectUnreadable("TingFi.xcodeproj/project.pbxproj")
        }
        guard let whitelist = Glass.macWhitelistEntries(from: pbxproj) else {
            throw Glass.ContractError.whitelistUnreadable("TingFiMac 白名单缺失")
        }
        return whitelist.contains("Mac/MacFormRow.swift")
    }
}

@Suite("macOS 表单规范契约")
struct MacFormSpecContractTests {
    @Test("macOS 全量字段：无带 label 的 TextField/SecureField 直接挂玻璃，无示例 URL 当 label")
    func noLabeledGlassFields() throws {
        typealias Contract = MacFormSpecContract
        let violations = try Contract.scanViolations()
        #expect(
            violations.isEmpty,
            "macOS 表单字段违反规范（见 docs/mac-form-spec.md）：\(violations.map(\.description).joined(separator: "；"))"
        )
    }

    @Test("MacFormRow 定义在 TingFi/Mac 且登记进 TingFiMac 白名单")
    func formRowRegistered() throws {
        typealias Contract = MacFormSpecContract
        let source = try MacGlassPresentationContract.read(Contract.rowComponentPath)
        let skeleton = MacGlassPresentationContract.stripCommentsAndStrings(source)
        #expect(skeleton.contains("struct MacFormRow"))
        #expect(skeleton.contains("LabeledContent"))
        #expect(skeleton.contains("maxWidth: .infinity"))
        #expect(try Contract.macFormRowRegistered())
    }

    @Test("WebDAVServerEditorView：macOS 分支用 MacFormRow + prompt 示例地址，无 NavigationStack/navigationTitle")
    func webDAVEditorUsesFormRowAndPrompt() throws {
        typealias Contract = MacFormSpecContract
        let source = try MacGlassPresentationContract.read(Contract.webDAVEditorPath)
        let active = Contract.macOSActiveSource(source)
        let skeleton = MacGlassPresentationContract.stripCommentsAndStrings(active)
        #expect(active.contains("\"\(Contract.exampleServerURL)\""))
        #expect(skeleton.contains("MacFormRow("))
        #expect(skeleton.contains("prompt: Text(Self.exampleServerURL)"))
        #expect(active.contains("SecureField(\"\""))
        #expect(!skeleton.contains("navigationTitle"))
        #expect(!skeleton.contains("NavigationStack"))
        #expect(!skeleton.contains("ToolbarItem"))
        // iOS 分支保留 NavigationStack / navigationTitle
        let iosSource = source.replacingOccurrences(of: "os(macOS)", with: "os(iOS)")
        let iosSkeleton = MacGlassPresentationContract.stripCommentsAndStrings(
            Contract.macOSActiveSource(iosSource)
        )
        #expect(iosSkeleton.contains("NavigationStack"))
        #expect(iosSkeleton.contains("navigationTitle"))
    }

    @Test("迁移过的文件都走 MacFormRow / 紧凑字段 / macSettingsGlassTextEditor")
    func migratedFilesFollowSpec() throws {
        typealias Contract = MacFormSpecContract
        for path in Contract.formRowFiles {
            let source = try MacGlassPresentationContract.read(path)
            let skeleton = MacGlassPresentationContract.stripCommentsAndStrings(Contract.macOSActiveSource(source))
            #expect(skeleton.contains("MacFormRow("), "\(path) 未使用 MacFormRow")
        }
        for path in Contract.compactFieldFiles {
            let source = try MacGlassPresentationContract.read(path)
            let skeleton = MacGlassPresentationContract.stripCommentsAndStrings(Contract.macOSActiveSource(source))
            #expect(skeleton.contains("prompt: Text("), "\(path) 紧凑字段缺少 prompt:")
            #expect(skeleton.contains(".accessibilityLabel("), "\(path) 紧凑字段缺少 accessibilityLabel")
            #expect(skeleton.contains("TextField(") || skeleton.contains("SecureField("), "\(path) 找不到字段调用")
        }
        let multiLineSource = try MacGlassPresentationContract.read(Contract.multiLineEditorPath)
        let multiLineSkeleton = MacGlassPresentationContract.stripCommentsAndStrings(
            Contract.macOSActiveSource(multiLineSource)
        )
        #expect(multiLineSkeleton.contains("TextEditor("))
        #expect(multiLineSkeleton.contains(".macSettingsGlassTextEditor()"))
    }

    @Test("反例自证：带 label 的 TextField + glass 必红；空 title / iOS 分支 / 注释 / 字符串不误报")
    func labeledFieldDetectorSelfTest() {
        typealias Contract = MacFormSpecContract
        let bad = """
        struct BadRow: View {
            var body: some View {
                Form {
                    TextField(WebDAVStrings.serverName, text: $name)
                        .macSettingsGlassField()
                }
                .macSheetGlassListBackground()
            }
        }
        """
        let badViolations = Contract.labeledGlassFieldViolations(in: bad)
        #expect(badViolations.count == 1)
        #expect(badViolations.first?.line == 4)

        let badLiteral = "SecureField(\"Password\", text: $pw)\n    .macSettingsGlassField()\n"
        #expect(Contract.labeledGlassFieldViolations(in: badLiteral).count == 1)

        let good = """
        struct GoodRow: View {
            var body: some View {
                MacFormRow(WebDAVStrings.serverName) {
                    TextField("", text: $name)
                        .macSettingsGlassField()
                }
            }
        }
        """
        #expect(Contract.labeledGlassFieldViolations(in: good).isEmpty)

        // 示例地址当 label：即使不挂玻璃也违规
        let exampleLabel = "TextField(\"\(Contract.exampleServerURL)\", text: $url).macSettingsGlassField()\n"
        #expect(Contract.labeledGlassFieldViolations(in: exampleLabel).count == 1)

        // iOS 分支（共享文件）不参与 macOS 规矩
        let iosBranch = """
        #if os(iOS)
            TextField(WebDAVStrings.serverName, text: $name)
                .macSettingsGlassField()
        #else
            TextField("", text: $name)
                .macSettingsGlassField()
        #endif
        """
        #expect(Contract.labeledGlassFieldViolations(in: iosBranch).isEmpty)

        // 注释 / 字符串里的写法不算
        let commented = "// TextField(\"x\", text: $t).macSettingsGlassField()\nlet a = 1\n"
        #expect(Contract.labeledGlassFieldViolations(in: commented).isEmpty)
        let inString = "let s = \"TextField(\\\"x\\\", text: $t).macSettingsGlassField()\"\n"
        #expect(Contract.labeledGlassFieldViolations(in: inString).isEmpty)
    }
}
