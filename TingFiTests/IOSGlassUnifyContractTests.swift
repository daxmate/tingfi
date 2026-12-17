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
//       另点名 8 个本批补齐的页面/弹层文件必须含统一入口 token。
//    2. Form/List 内 Section 行底：点名文件含 Section 时必须用 .glassClearRowBackground()
//       （或白名单写理由）。
//    3. 反第二实现：ArtworkGlassBackdrop.swift 必须仍是唯一判据/视觉实现（结构 token 齐全），
//       其它文件不得重新声明玻璃结构；点名页面不得自造模糊层/雾面数值。
//
//  扫描前剥注释与字符串字面量（注释里的写法不算接入）；判定是纯 Foundation 字符串逻辑，
//  本地用 swiftc 可独立复算（见 SCAN-BEGIN/SCAN-END 区块）。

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
    /// 本批点名补齐的 8 个页面/弹层文件（T1 / T14 / T15 / 排序方案 / 自制歌词）
    static let requiredGlassFiles: [String] = [
        "TingFi/Views/OnlineLibrary/WebDAVSettingsView.swift",
        "TingFi/Views/Albums/AlbumMergeSettingsView.swift",
        "TingFi/Views/Utility/RemotePlaybackView.swift",
        "TingFi/Views/OnlineLibrary/WebDAVServerEditorView.swift",
        "TingFi/Views/OnlineLibrary/WebDAVLibraryView.swift",
        "TingFi/Views/Shared/AlbumCoverSearchSheet.swift",
        "TingFi/Views/Shared/TrackSortPresetUI.swift",
        "TingFi/Views/Shared/LyricsDraftSheet.swift",
    ]
    /// 页面白名单：只允许「既存（T 批之前）未接玻璃」与「演示画布」；新增页面必须接统一入口。
    /// 条目失效（路径不存在 / 不再被识别为页面 / 已接入口）都会报红，逼迫同步清理。
    static let pageWhitelist: [String: String] = [
        "TingFi/Views/Library/ReclaimAreaView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Library/DuplicateSongsView.swift": "既存页面（B4 批，T 批之前）：有 .glassClearRowBackground() 但缺页面级入口，本批范围外",
        "TingFi/Views/Playlists/PlaylistManagementView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Utility/EQImportViews.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Utility/GraphicEQ10BandEditorView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Utility/ManualEQEditorView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Utility/Settings/SettingsLastFMView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Utility/Settings/SettingsNotificationsView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
        "TingFi/Views/Utility/SyncDeviceNameEditorView.swift": "既存页面（T 批之前），本批范围外，未接统一入口",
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
            let stripped = stripCommentsAndStrings(sources[path] ?? "")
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
            let stripped = stripCommentsAndStrings(source)
            if !hasGlassEntry(stripped) {
                violations.append("\(path) 未接入统一玻璃入口（缺 \(glassEntryTokens.joined(separator: " / "))）")
            }
        }
        return violations
    }

    /// 守卫 2：点名文件里含 Section 的必须清行底（或白名单写理由）
    static func sectionGlassViolations(
        sources: [String: String],
        files: [String] = requiredGlassFiles,
        exempt: [String: String] = sectionExempt
    ) -> [String] {
        var violations: [String] = []
        for path in files.sorted() {
            guard let source = sources[path] else {
                violations.append("点名文件读不到（fail-closed）：\(path)")
                continue
            }
            let stripped = stripCommentsAndStrings(source)
            guard hasSection(stripped), exempt[path] == nil else { continue }
            if !stripped.contains("glassClearRowBackground") {
                violations.append("\(path) 含 Section 但缺少 .glassClearRowBackground()（玻璃生效时行底会盖住封面）")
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

    @Test("守卫 1：8 个点名页面/弹层文件都在且已接入")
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

    @Test("守卫 2：点名文件含 Section 的都用 .glassClearRowBackground()")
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
        let violations = IOSGlassUnifyContract.sectionGlassViolations(sources: [path: bad], files: [path])
        #expect(violations.count == 1)
        #expect(violations.first?.contains("WebDAVSettingsView.swift") == true)

        let good = bad.replacingOccurrences(
            of: "Section { Text(\"x\") }",
            with: "Section { Text(\"x\") }.glassClearRowBackground()"
        )
        #expect(IOSGlassUnifyContract.sectionGlassViolations(sources: [path: good], files: [path]).isEmpty)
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
