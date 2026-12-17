//
//  IOSGlassUnifyContractTests.swift
//  TingFiTests
//
//  target: ios-only
//
//  iOS 毛玻璃统一入口的形状契约（2026-12-17，与 macOS 两批毛玻璃统一入口同口径：
//  页面/弹层的毛玻璃都从 ArtworkGlassBackdrop.swift 的唯一入口取，不能各写各的，并防漏）。
//
//  守卫（全部 fail-closed：仓库根 / 文件读不到 = 红）：
//    1. 页面/弹层必须走统一入口：扫描 TingFi/Views/** 中含 Form/List/NavigationStack 且带
//       .navigationTitle( 的文件；未接入口且不在白名单 → 红并点名文件；白名单路径不存在、
//       不再被识别为页面、或已接入口却仍留在白名单 → 红（白名单不腐烂）。
//       另点名 17 个本批/上一批补齐的页面/弹层文件必须含统一入口 token。
//    2. 全量 Section 行底：扫描 TingFi/Views/** 每个 SwiftUI Section（含跨行 Section(...) { }、
//       header/footer 形式、子视图/共享片段里的 Section），必须挂 .glassClearRowBackground()
//       （或 sectionExempt 写理由，目前为空）。逐 Section 判定，不是文件级计数。
//    3. 反第二实现：ArtworkGlassBackdrop.swift 必须仍是唯一判据/视觉实现（结构 token 齐全），
//       其它文件不得重新声明玻璃结构；点名页面不得自造模糊层/雾面数值。
//
//  扫描前剥注释与字符串字面量（注释里的写法不算接入），再按 iOS 分支过滤 #if os(macOS) 块；
//  判定是纯 Foundation 字符串逻辑，本地用 swiftc 可独立复算（见 SCAN-BEGIN/SCAN-END 区块）。

// SCAN-BEGIN —— 以下到 SCAN-END 之间是纯逻辑（只用 Foundation 字符串 API，不碰文件系统）
import Foundation
import Testing

enum IOSGlassUnifyContract {
    static let viewsDirectory = "TingFi/Views"
    /// 唯一视觉实现（判据 / 视觉 / 容器都在这个文件里）
    static let implementationPath = "TingFi/Views/Utility/ArtworkGlassBackdrop.swift"
    /// 统一玻璃入口 token（页面级；glassClearRowBackground 只清行底，不单独算页面入口）
    static let glassEntryTokens = [
        "artworkGlassGroupedList",
        "artworkGlassScreen",
        "ArtworkGlassScreenBackground",
    ]
    /// 点名补齐的页面/弹层文件（上一批 8 个 + 本批 9 个）
    static let requiredGlassFiles: [String] = [
        "TingFi/Views/OnlineLibrary/WebDAVSettingsView.swift",
        "TingFi/Views/Albums/AlbumMergeSettingsView.swift",
        "TingFi/Views/Utility/RemotePlaybackView.swift",
        "TingFi/Views/OnlineLibrary/WebDAVServerEditorView.swift",
        "TingFi/Views/OnlineLibrary/WebDAVLibraryView.swift",
        "TingFi/Views/Shared/AlbumCoverSearchSheet.swift",
        "TingFi/Views/Shared/TrackSortPresetUI.swift",
        "TingFi/Views/Shared/LyricsDraftSheet.swift",
        "TingFi/Views/Library/ReclaimAreaView.swift",
        "TingFi/Views/Library/DuplicateSongsView.swift",
        "TingFi/Views/Playlists/PlaylistManagementView.swift",
        "TingFi/Views/Utility/EQImportViews.swift",
        "TingFi/Views/Utility/GraphicEQ10BandEditorView.swift",
        "TingFi/Views/Utility/ManualEQEditorView.swift",
        "TingFi/Views/Utility/Settings/SettingsLastFMView.swift",
        "TingFi/Views/Utility/Settings/SettingsNotificationsView.swift",
        "TingFi/Views/Utility/SyncDeviceNameEditorView.swift",
    ]
    /// 页面白名单：只允许「演示画布」；新增页面必须接统一入口。
    /// 条目失效（路径不存在 / 不再被识别为页面 / 已接入口）都会报红，逼迫同步清理。
    static let pageWhitelist: [String: String] = [
        "TingFi/Views/Utility/GuideDemoSyncScreens.swift": "帮助页演示画布（非真实页面，按 393×852 画布复刻）",
    ]
    /// 含 Section 但可不清行底的白名单（路径 → 理由）；目前为空
    static let sectionExempt: [String: String] = [:]
    /// 唯一实现必须存在的结构 token（任缺一 = 守卫失效）
    static let implementationTokens = [
        "PlayerGlassBackground.isActive",
        "ArtworkGlassScreenActivation",
        "ArtworkGlassScreenBackground",
        "ArtworkGlassGroupedListModifier",
        "artworkGlassGroupedList",
        "artworkGlassScreen",
        "glassClearRowBackground",
    ]
    /// 玻璃结构第二实现判定（除唯一实现文件外不得出现这些声明）
    static let duplicateDefinitionPatterns = [
        #"\bstruct\s+ArtworkGlassBackdrop\b"#,
        #"\benum\s+ArtworkGlassScreenActivation\b"#,
        #"\bstruct\s+ArtworkGlassScreenBackground\b"#,
        #"\bstruct\s+ArtworkGlassGroupedListModifier\b"#,
        #"\bstruct\s+GlassClearRowBackground\b"#,
    ]
    /// 点名页面不得自造的玻璃视觉
    static let forbiddenSelfComposedGlass = [
        "ArtworkBlurBackground(",
        "Color.white.opacity(0.62)",
        "Color.black.opacity(0.36)",
    ]

    /// 去掉 // 行注释、/* */ 块注释与字符串字面量（保持换行，便于定位；与 Mac 契约同口径）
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

    /// 按 iOS 实编分支过滤条件编译指令（#if os(macOS) 整块丢弃，#if os(iOS) 保留内容；
    /// 其余条件（DEBUG / canImport 等）按保留处理，保守扫描）。逐行处理，去掉指令行本身。
    static func stripConditionalDirectives(_ stripped: String) -> String {
        var result: [String] = []
        var stack: [(parentActive: Bool, branchActive: Bool)] = []
        var active = true
        for line in stripped.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if") {
                let condition = !trimmed.contains("os(macOS)")
                stack.append((active, condition))
                active = active && condition
                result.append("")
            } else if trimmed.hasPrefix("#elseif") {
                if let last = stack.popLast() {
                    let flipped = !last.branchActive
                    stack.append((last.parentActive, flipped))
                    active = last.parentActive && flipped
                }
                result.append("")
            } else if trimmed.hasPrefix("#else") {
                if let last = stack.popLast() {
                    let flipped = !last.branchActive
                    stack.append((last.parentActive, flipped))
                    active = last.parentActive && flipped
                }
                result.append("")
            } else if trimmed.hasPrefix("#endif") {
                if let last = stack.popLast() {
                    active = last.parentActive
                }
                result.append("")
            } else {
                result.append(active ? String(line) : "")
            }
        }
        return result.joined(separator: "\n")
    }

    /// 剥注释/字符串 + 过滤到 iOS 活跃分支（页面与 Section 守卫共用口径）
    static func iosActiveSource(_ source: String) -> String {
        stripConditionalDirectives(stripCommentsAndStrings(source))
    }

    /// 逐 Section 判定：返回缺少 .glassClearRowBackground() 的 Section 个数。
    /// 支持 `Section { }`、`Section(...) { }` 与 `header/footer` 尾闭包；
    /// 检查 Section 表达式结束后的修饰器链是否含 glassClearRowBackground。
    static func sectionsMissingClearRowBackground(_ stripped: String) -> Int {
        let chars = Array(stripped)
        let n = chars.count
        func isIdent(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        func skipWS(_ start: Int) -> Int {
            var i = start
            while i < n, chars[i].isWhitespace { i += 1 }
            return i
        }
        func skipBalanced(_ start: Int) -> Int? {
            let open = chars[start]
            let close: Character = open == "(" ? ")" : "}"
            var depth = 0
            var i = start
            while i < n {
                if chars[i] == open {
                    depth += 1
                } else if chars[i] == close {
                    depth -= 1
                    if depth == 0 { return i + 1 }
                }
                i += 1
            }
            return nil
        }
        func matchesIdent(_ word: String, at start: Int) -> Bool {
            let wordChars = Array(word)
            guard start >= 0, start + wordChars.count <= n else { return false }
            for k in 0 ..< wordChars.count where chars[start + k] != wordChars[k] { return false }
            if start > 0, isIdent(chars[start - 1]) { return false }
            if start + wordChars.count < n, isIdent(chars[start + wordChars.count]) { return false }
            return true
        }
        var missing = 0
        var i = 0
        while i < n {
            guard matchesIdent("Section", at: i) else {
                i += 1
                continue
            }
            var j = skipWS(i + 7)
            guard j < n, chars[j] == "{" || chars[j] == "(" else {
                i += 1
                continue
            }
            if chars[j] == "(" {
                guard let end = skipBalanced(j) else {
                    i += 1
                    continue
                }
                j = skipWS(end)
            }
            guard j < n, chars[j] == "{" else {
                i += 1
                continue
            }
            guard let contentEnd = skipBalanced(j) else {
                i += 1
                continue
            }
            j = contentEnd
            while true {
                let k = skipWS(j)
                var labelMatched = false
                for label in ["header", "footer"] where matchesIdent(label, at: k) {
                    var kk = skipWS(k + label.count)
                    if kk < n, chars[kk] == ":" { kk = skipWS(kk + 1) }
                    if kk < n, chars[kk] == "{" {
                        if let end = skipBalanced(kk) {
                            j = end
                            labelMatched = true
                            break
                        }
                    }
                }
                if !labelMatched { break }
            }
            var p = j
            var hasClear = false
            while true {
                p = skipWS(p)
                guard p < n, chars[p] == "." else { break }
                p += 1
                let nameStart = p
                while p < n, isIdent(chars[p]) { p += 1 }
                let name = String(chars[nameStart ..< p])
                if name == "glassClearRowBackground" {
                    hasClear = true
                    break
                }
                p = skipWS(p)
                if p < n, chars[p] == "(" {
                    guard let end = skipBalanced(p) else { break }
                    p = end
                }
                p = skipWS(p)
                if p < n, chars[p] == "{" {
                    guard let end = skipBalanced(p) else { break }
                    p = end
                }
            }
            if !hasClear { missing += 1 }
            i = j
        }
        return missing
    }

    /// 页面/弹层判定：含 Form { / List { / NavigationStack 且带 .navigationTitle(
    static func isPage(_ stripped: String) -> Bool {
        let hasLayout = stripped.range(of: #"\b(Form|List)\s*\{"#, options: .regularExpression) != nil
            || stripped.contains("NavigationStack")
        return hasLayout && stripped.contains(".navigationTitle(")
    }

    /// 是否出现页面级统一玻璃入口 token
    static func hasGlassEntry(_ stripped: String) -> Bool {
        glassEntryTokens.contains(where: { stripped.contains($0) })
    }

    /// 是否含 Section（含 Section(…) { 形式）
    static func hasSection(_ stripped: String) -> Bool {
        stripped.range(of: #"\bSection\b\s*[({]"#, options: .regularExpression) != nil
    }

    /// 守卫 1：页面/弹层统一入口 + 白名单 fail-closed + 点名文件接入
    static func pageGlassViolations(
        sources: [String: String],
        whitelist: [String: String] = pageWhitelist,
        requiredFiles: [String] = requiredGlassFiles
    ) -> [String] {
        var violations: [String] = []
        let prefix = viewsDirectory + "/"
        let viewPaths = sources.keys.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".swift") }.sorted()
        for path in viewPaths {
            let stripped = iosActiveSource(sources[path] ?? "")
            if isPage(stripped) {
                if let reason = whitelist[path] {
                    if hasGlassEntry(stripped) {
                        violations.append("\(path) 已接入统一玻璃入口但仍留在白名单（原因：\(reason)）→ 请移除白名单条目")
                    }
                } else if !hasGlassEntry(stripped) {
                    violations.append("\(path) 是页面/弹层但未接入统一玻璃入口（缺 \(glassEntryTokens.joined(separator: " / "))）")
                }
            } else if let reason = whitelist[path] {
                violations.append("\(path) 白名单失效：不再被识别为页面（原因：\(reason)）→ 请移除白名单条目")
            }
        }
        for path in whitelist.keys.sorted() where sources[path] == nil {
            violations.append("白名单路径不存在（fail-closed）：\(path)")
        }
        for path in requiredFiles.sorted() {
            guard let source = sources[path] else {
                violations.append("点名页面/弹层读不到（fail-closed）：\(path)")
                continue
            }
            let stripped = iosActiveSource(source)
            if !hasGlassEntry(stripped) {
                violations.append("\(path) 未接入统一玻璃入口（缺 \(glassEntryTokens.joined(separator: " / "))）")
            }
        }
        return violations
    }

    /// 守卫 2：TingFi/Views/** 每个 SwiftUI Section 都必须挂 .glassClearRowBackground()
    /// （全量扫描，覆盖子视图/共享片段；注释/字符串与 macOS-only 分支不算）
    static func sectionGlassViolations(
        sources: [String: String],
        exempt: [String: String] = sectionExempt
    ) -> [String] {
        var violations: [String] = []
        let prefix = viewsDirectory + "/"
        let viewPaths = sources.keys.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".swift") }.sorted()
        for path in viewPaths {
            guard let source = sources[path] else { continue }
            guard exempt[path] == nil else { continue }
            let missing = sectionsMissingClearRowBackground(iosActiveSource(source))
            if missing > 0 {
                violations.append("\(path) 有 \(missing) 个 Section 缺少 .glassClearRowBackground()（玻璃生效时行底会盖住封面）")
            }
        }
        for path in exempt.keys.sorted() where sources[path] == nil {
            violations.append("Section 豁免路径不存在（fail-closed）：\(path)")
        }
        return violations
    }

    /// 守卫 3：唯一判据/视觉实现（结构 token 齐全 + 无第二实现 + 点名页不自造玻璃）
    static func singleImplementationViolations(
        sources: [String: String],
        pinnedFiles: [String] = requiredGlassFiles
    ) -> [String] {
        var violations: [String] = []
        if let implementation = sources[implementationPath] {
            let strippedImpl = stripCommentsAndStrings(implementation)
            for token in implementationTokens where !strippedImpl.contains(token) {
                violations.append("\(implementationPath) 缺少唯一实现结构 token：\(token)")
            }
        } else {
            violations.append("唯一视觉实现读不到（fail-closed）：\(implementationPath)")
        }
        for path in sources.keys.sorted() where path != implementationPath {
            let stripped = stripCommentsAndStrings(sources[path] ?? "")
            for pattern in duplicateDefinitionPatterns where stripped.range(of: pattern, options: .regularExpression) != nil {
                violations.append("\(path) 出现玻璃结构第二实现（\(pattern)）→ 必须复用 \(implementationPath)")
            }
        }
        for path in pinnedFiles.sorted() {
            guard let source = sources[path] else { continue }
            let stripped = stripCommentsAndStrings(source)
            for token in forbiddenSelfComposedGlass where stripped.contains(token) {
                violations.append("\(path) 自造玻璃视觉层（\(token)）→ 必须走统一入口")
            }
        }
        return violations
    }
}
// SCAN-END

private enum IOSGlassUnifyFixture {
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    enum FixtureError: Error {
        case unreadable(String)
    }

    /// 读取 TingFi/**/*.swift（相对仓库根路径 → 源码）；目录/文件读不到即抛错（fail-closed）
    static func loadSwiftSources() throws -> [String: String] {
        let root = repositoryRoot.appendingPathComponent("TingFi")
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw FixtureError.unreadable("TingFi")
        }
        let prefix = repositoryRoot.path + "/"
        var sources: [String: String] = [:]
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw FixtureError.unreadable(url.path)
            }
            sources[url.path.replacingOccurrences(of: prefix, with: "")] = text
        }
        guard !sources.isEmpty else { throw FixtureError.unreadable("TingFi/**/*.swift") }
        return sources
    }
}

// MARK: - 真实源码守卫

struct IOSGlassUnifyContractTests {
    @Test("守卫 1：所有 iOS 页面/弹层走统一玻璃入口（新页面漏接 → 红，白名单 fail-closed）")
    func allPagesUseUnifiedGlassEntry() throws {
        let sources = try IOSGlassUnifyFixture.loadSwiftSources()
        let violations = IOSGlassUnifyContract.pageGlassViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 1：17 个点名页面/弹层文件都在且已接入")
    func namedFilesAreGlassed() throws {
        let sources = try IOSGlassUnifyFixture.loadSwiftSources()
        for path in IOSGlassUnifyContract.requiredGlassFiles {
            guard let source = sources[path] else {
                Issue.record("点名文件读不到（fail-closed）：\(path)")
                continue
            }
            let stripped = IOSGlassUnifyContract.stripCommentsAndStrings(source)
            #expect(
                IOSGlassUnifyContract.hasGlassEntry(stripped),
                "\(path) 未接入统一玻璃入口"
            )
        }
    }

    @Test("守卫 2：TingFi/Views 每个 Section 都挂 .glassClearRowBackground()")
    func namedSectionsClearRowBackground() throws {
        let sources = try IOSGlassUnifyFixture.loadSwiftSources()
        let violations = IOSGlassUnifyContract.sectionGlassViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 3：ArtworkGlassBackdrop.swift 仍是唯一判据/视觉实现（无第二实现）")
    func unifiedGlassHasSingleImplementation() throws {
        let sources = try IOSGlassUnifyFixture.loadSwiftSources()
        let violations = IOSGlassUnifyContract.singleImplementationViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }
}

// MARK: - 自证（合成字符串必红/必绿）

struct IOSGlassUnifySelfProofTests {
    @Test("自证：新页面带 Form + navigationTitle 但没接玻璃 ⇒ 红并点名文件")
    func syntheticUnglassedPageIsCaught() {
        let path = "TingFi/Views/New/NewSettingsPage.swift"
        let sources = [path: """
        struct NewSettingsPage: View {
            var body: some View {
                Form { Text("hello") }
                    .navigationTitle("new")
            }
        }
        """]
        let violations = IOSGlassUnifyContract.pageGlassViolations(
            sources: sources,
            whitelist: [:],
            requiredFiles: []
        )
        #expect(violations.count == 1)
        #expect(violations.first?.contains("NewSettingsPage.swift") == true)
    }

    @Test("自证：新页面带 NavigationStack + navigationTitle 但没接玻璃 ⇒ 红")
    func syntheticUnglassedNavigationStackPageIsCaught() {
        let path = "TingFi/Views/New/NewCustomPage.swift"
        let sources = [path: """
        struct NewCustomPage: View {
            var body: some View {
                NavigationStack {
                    VStack { Text("x") }
                        .navigationTitle("custom")
                }
            }
        }
        """]
        let violations = IOSGlassUnifyContract.pageGlassViolations(
            sources: sources,
            whitelist: [:],
            requiredFiles: []
        )
        #expect(violations.count == 1)
        #expect(violations.first?.contains("NewCustomPage.swift") == true)
    }

    @Test("自证：页面接入统一入口 token ⇒ 绿")
    func syntheticGlassedPagePasses() {
        let path = "TingFi/Views/New/NewSettingsPage.swift"
        let sources = [path: """
        struct NewSettingsPage: View {
            var body: some View {
                Form { Text("hello") }
                    .artworkGlassGroupedList { Color.clear }
                    .navigationTitle("new")
            }
        }
        """]
        let violations = IOSGlassUnifyContract.pageGlassViolations(
            sources: sources,
            whitelist: [:],
            requiredFiles: []
        )
        #expect(violations.isEmpty)
    }

    @Test("自证：注释/字符串里的入口 token 不算接入 ⇒ 红")
    func syntheticCommentOrStringDoesNotCount() {
        let path = "TingFi/Views/New/NewSettingsPage.swift"
        let sources = [path: """
        struct NewSettingsPage: View {
            // .artworkGlassGroupedList { Color.clear }
            var body: some View {
                Form { Text("artworkGlassGroupedList") }
                    .navigationTitle("new")
            }
        }
        """]
        let violations = IOSGlassUnifyContract.pageGlassViolations(
            sources: sources,
            whitelist: [:],
            requiredFiles: []
        )
        #expect(violations.count == 1)
    }

    @Test("自证：白名单页面仍无玻璃 ⇒ 绿；已接玻璃仍在白名单 / 路径不存在 / 不再像页面 ⇒ 红")
    func syntheticWhitelistFailClosed() {
        let path = "TingFi/Views/Library/ReclaimAreaView.swift"
        let page = """
        struct V: View {
            var body: some View {
                List { Text("x") }
                    .navigationTitle("t")
            }
        }
        """
        let allowed = IOSGlassUnifyContract.pageGlassViolations(
            sources: [path: page],
            whitelist: [path: "legacy"],
            requiredFiles: []
        )
        #expect(allowed.isEmpty)

        let glassed = IOSGlassUnifyContract.pageGlassViolations(
            sources: [path: page + "\n.artworkGlassScreen { Color.clear }"],
            whitelist: [path: "legacy"],
            requiredFiles: []
        )
        #expect(!glassed.isEmpty && glassed[0].contains("ReclaimAreaView.swift"))

        let missing = IOSGlassUnifyContract.pageGlassViolations(
            sources: [:],
            whitelist: [path: "legacy"],
            requiredFiles: []
        )
        #expect(!missing.isEmpty)

        let notPage = IOSGlassUnifyContract.pageGlassViolations(
            sources: [path: "struct V: View { var body: some View { Text(\"x\") } }"],
            whitelist: [path: "legacy"],
            requiredFiles: []
        )
        #expect(!notPage.isEmpty)
    }

    @Test("自证：含 Section 缺 .glassClearRowBackground() ⇒ 红；补上 ⇒ 绿")
    func syntheticSectionWithoutClearRowIsCaught() {
        let path = "TingFi/Views/OnlineLibrary/WebDAVSettingsView.swift"
        let bad = """
        struct V: View {
            var body: some View {
                Form {
                    Section { Text("x") }
                }
                .artworkGlassGroupedList { Color.clear }
                .navigationTitle("t")
            }
        }
        """
        let violations = IOSGlassUnifyContract.sectionGlassViolations(sources: [path: bad])
        #expect(violations.count == 1)
        #expect(violations.first?.contains("WebDAVSettingsView.swift") == true)

        let good = bad.replacingOccurrences(
            of: "Section { Text(\"x\") }",
            with: "Section { Text(\"x\") }.glassClearRowBackground()"
        )
        #expect(IOSGlassUnifyContract.sectionGlassViolations(sources: [path: good]).isEmpty)
    }

    @Test("自证：子视图（无 navigationTitle）里的 Section 缺清底 ⇒ 红并点名文件")
    func syntheticSubviewSectionIsCaught() {
        let path = "TingFi/Views/Utility/Settings/SomeSubSection.swift"
        let bad = """
        struct SomeSubSection: View {
            var body: some View {
                Section {
                    Text("x")
                } header: {
                    Text("h")
                }
            }
        }
        """
        let violations = IOSGlassUnifyContract.sectionGlassViolations(sources: [path: bad])
        #expect(violations.count == 1)
        #expect(violations.first?.contains("SomeSubSection.swift") == true)

        let good = """
        struct SomeSubSection: View {
            var body: some View {
                Section {
                    Text("x")
                } header: {
                    Text("h")
                }
                .glassClearRowBackground()
            }
        }
        """
        #expect(IOSGlassUnifyContract.sectionGlassViolations(sources: [path: good]).isEmpty)
    }

    @Test("自证：多 Section 只漏一个 ⇒ 红且计数；header/footer 后的清底算在 Section 链上")
    func syntheticPerSectionCounting() {
        let path = "TingFi/Views/Utility/Settings/TwoSections.swift"
        let source = """
        struct TwoSections: View {
            var body: some View {
                Form {
                    Section("A") { Text("a") }
                        .glassClearRowBackground()
                    Section {
                        Text("b")
                    } header: {
                        Text("h")
                    } footer: {
                        Text("f")
                    }
                }
            }
        }
        """
        let violations = IOSGlassUnifyContract.sectionGlassViolations(sources: [path: source])
        #expect(violations.count == 1)
        #expect(violations.first?.contains("TwoSections.swift") == true)
        #expect(violations.first?.contains("1 个 Section") == true)

        let fixed = """
        struct TwoSections: View {
            var body: some View {
                Form {
                    Section("A") { Text("a") }
                        .glassClearRowBackground()
                    Section {
                        Text("b")
                    } header: {
                        Text("h")
                    } footer: {
                        Text("f")
                    }
                    .glassClearRowBackground()
                }
            }
        }
        """
        #expect(IOSGlassUnifyContract.sectionGlassViolations(sources: [path: fixed]).isEmpty)
    }

    @Test("自证：iOS 条件分支里的清底有效；注释/字符串里的清底不算；macOS-only Section 不误报")
    func syntheticConditionalBranches() {
        let path = "TingFi/Views/OnlineLibrary/SharedConditional.swift"
        let iosClear = """
        struct V: View {
            var body: some View {
                Form {
                    Section { Text("x") }
                    #if os(iOS)
                    .glassClearRowBackground()
                    #endif
                }
            }
        }
        """
        #expect(IOSGlassUnifyContract.sectionGlassViolations(sources: [path: iosClear]).isEmpty)

        let commentOnly = """
        struct V: View {
            var body: some View {
                Form {
                    Section { Text("x") }
                    // .glassClearRowBackground()
                }
            }
        }
        """
        let commentViolations = IOSGlassUnifyContract.sectionGlassViolations(sources: [path: commentOnly])
        #expect(commentViolations.count == 1)

        let macOnly = """
        struct V: View {
            var body: some View {
                Form {
                    #if os(macOS)
                    Section { Text("x") }
                    #endif
                    Section { Text("y") }
                        .glassClearRowBackground()
                }
            }
        }
        """
        #expect(IOSGlassUnifyContract.sectionGlassViolations(sources: [path: macOnly]).isEmpty)
    }

    @Test("自证：唯一实现缺结构 token / 第二实现 / 点名页自造雾面 ⇒ 红")
    func syntheticSingleImplementationGuard() {
        let baseImpl = IOSGlassUnifyContract.implementationTokens.joined(separator: "\n")
        #expect(
            IOSGlassUnifyContract.singleImplementationViolations(
                sources: [IOSGlassUnifyContract.implementationPath: baseImpl],
                pinnedFiles: []
            ).isEmpty
        )

        let missingToken = baseImpl.replacingOccurrences(of: "ArtworkGlassGroupedListModifier", with: "")
        let missing = IOSGlassUnifyContract.singleImplementationViolations(
            sources: [IOSGlassUnifyContract.implementationPath: missingToken],
            pinnedFiles: []
        )
        #expect(!missing.isEmpty)

        let duplicate = IOSGlassUnifyContract.singleImplementationViolations(
            sources: [
                IOSGlassUnifyContract.implementationPath: baseImpl,
                "TingFi/Views/New/SecondGlass.swift": "struct ArtworkGlassScreenBackground {\n}",
            ],
            pinnedFiles: []
        )
        #expect(!duplicate.isEmpty && duplicate[0].contains("SecondGlass.swift"))

        let path = IOSGlassUnifyContract.requiredGlassFiles[0]
        let selfComposed = IOSGlassUnifyContract.singleImplementationViolations(
            sources: [
                IOSGlassUnifyContract.implementationPath: baseImpl,
                path: "Form { Text(\"x\").background(ArtworkBlurBackground(artwork: nil, cacheKey: nil)) }",
            ],
            pinnedFiles: [path]
        )
        #expect(!selfComposed.isEmpty && selfComposed[0].contains("WebDAVSettingsView.swift"))
    }
}
