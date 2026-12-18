//
//  LibraryCardStyleContractTests.swift
//  TingFiTests
//
//  target: ios-only
//
//  曲库子页列表行卡片样式统一契约（2026-12-17）：
//  媒体库首页分区行、所有歌曲/我喜欢曲目行、艺术家列表行共用唯一卡片表面
//  LibraryCardSurface.swift；禁止各页再手写旧版 raw 卡片（0.7/0.8 材质底、重复阴影）。
//
//  守卫（全部 fail-closed：仓库根 / 文件读不到 = 红）：
//    1. 共享表面文件存在且结构 token 齐全（材质 0.8 + radius12 + accent 阴影 + 入口函数）。
//    2. 三个消费文件都调用 .libraryCardSurface()。
//    3. 反向守卫：三个消费文件与 TingFi/Views/Library/*.swift 内不得再出现 raw 卡片表面
//       （.fill(.ultraThinMaterial) + .opacity(0.7/0.8) 与重复的 accent 卡片阴影）；
//       合法的胶囊/按钮 .ultraThinMaterial 用法不受影响。
//       本批明确不做搜索页（SearchResultsViews.swift / SearchResultsViews+SongRow.swift），
//       这两个文件保留旧卡片样式，显式豁免，等搜索页批次统一接入。
//    4. 指标断言：LibraryCardMetrics 四值 = 16 / 16 / 20 / 16，且外/行距与首页同源。
//
//  扫描前剥注释与字符串字面量（注释里的写法不算接入也不算违规）；判定是纯 Foundation 字符串逻辑。

// SCAN-BEGIN —— 以下到 SCAN-END 之间是纯逻辑（只用 Foundation 字符串 API，不碰文件系统）
import Foundation
import Testing

enum LibraryCardStyleContract {
    /// 卡片表面唯一实现
    static let sharedPath = "TingFi/Views/Shared/LibraryCardSurface.swift"
    /// 首页布局常量（LibraryCardMetrics 的外边距/行距与之同源）
    static let homeHeaderPath = "TingFi/Views/Library/LibraryHomeHeader.swift"
    /// 本批必须接入共享表面的三个消费文件
    static let consumerPaths: [String] = [
        "TingFi/Views/Library/LibraryView+SectionRow.swift",
        "TingFi/Views/Library/TrackListView.swift",
        "TingFi/Views/Artists/ArtistsScreen.swift",
    ]
    /// 反向守卫的曲库列表目录
    static let libraryDirectoryPrefix = "TingFi/Views/Library/"
    /// 本批明确不做搜索页：搜索行仍是旧卡片，豁免反向守卫
    static let outOfScopePaths: Set<String> = [
        "TingFi/Views/Library/SearchResultsViews.swift",
        "TingFi/Views/Library/SearchResultsViews+SongRow.swift",
    ]
    /// 唯一实现必须包含的表面 token
    static let surfaceTokens: [String] = [
        "fill(.ultraThinMaterial)",
        "opacity(0.8)",
        "DesignTokens.radius12",
        "accentColor.opacity(0.15)",
        "radius: 4",
        "x: 0",
        "y: 2",
        "func libraryCardSurface",
    ]
    /// 消费文件必须出现的调用入口
    static let consumerEntry = ".libraryCardSurface()"
    /// 指标定义（四值分别 = 首页 16 / 首页 16 / 20 / 16）
    static let metricsTokens: [String] = [
        "static let outerHorizontalMargin = LibraryHomeLayout.contentPadding",
        "static let rowSpacing = LibraryHomeLayout.rowSpacing",
        "static let innerHorizontalPadding = DesignTokens.space20",
        "static let innerVerticalPadding = DesignTokens.space16",
    ]
    /// 首页布局常量必须是 16
    static let homeLayoutTokens: [String] = [
        "static let rowSpacing = DesignTokens.space16",
        "static let contentPadding = DesignTokens.space16",
    ]
    /// raw 卡片表面（禁）：材质底 + 0.7/0.8 透明度、重复的 accent 卡片阴影
    static let rawCardPatterns: [String] = [
        // Swift:
        #"\.fill\(\.ultraThinMaterial\)\s*\.opacity\(0\.[78]\)"#,
        #"accentColor\.opacity\(0\.15\),\s*radius:\s*4"#,
    ]

    /// 去掉 // 行注释、/* */ 块注释与字符串字面量（保持换行，便于定位）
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

    /// 守卫 1：共享表面文件存在且表面 token 齐全
    static func sharedSurfaceViolations(sources: [String: String]) -> [String] {
        guard let source = sources[sharedPath] else {
            return ["共享卡片表面文件读不到（fail-closed）：\(sharedPath)"]
        }
        let stripped = stripCommentsAndStrings(source)
        var violations: [String] = []
        for token in surfaceTokens where !stripped.contains(token) {
            violations.append("\(sharedPath) 缺少卡片表面 token：\(token)")
        }
        return violations
    }

    /// 守卫 2：三个消费文件都接入 .libraryCardSurface()
    static func consumerViolations(sources: [String: String]) -> [String] {
        var violations: [String] = []
        for path in consumerPaths {
            guard let source = sources[path] else {
                violations.append("曲库视图文件读不到（fail-closed）：\(path)")
                continue
            }
            let stripped = stripCommentsAndStrings(source)
            if !stripped.contains(consumerEntry) {
                violations.append("\(path) 未接入 \(consumerEntry) → 必须调用共享卡片表面")
            }
        }
        return violations
    }

    /// 反向守卫扫描范围：三个消费文件 + TingFi/Views/Library/*.swift（去掉本批豁免的搜索页文件）
    static func rawCardScope(sources: [String: String]) -> [String] {
        sources.keys.sorted().filter { path in
            if consumerPaths.contains(path) { return true }
            guard path.hasPrefix(libraryDirectoryPrefix), path.hasSuffix(".swift") else { return false }
            return !outOfScopePaths.contains(path)
        }
    }

    /// 守卫 3：曲库视图不得再手写 raw 卡片表面
    static func rawCardViolations(sources: [String: String]) -> [String] {
        var violations: [String] = []
        for path in rawCardScope(sources: sources) {
            let stripped = stripCommentsAndStrings(sources[path] ?? "")
            for pattern in rawCardPatterns where stripped.range(of: pattern, options: .regularExpression) != nil {
                violations.append("\(path) 仍手写 raw 卡片表面（匹配 \(pattern)）→ 必须改用 \(consumerEntry)")
            }
        }
        return violations
    }

    /// 守卫 4：LibraryCardMetrics 四值 = 16 / 16 / 20 / 16，且外/行距与首页同源
    static func metricsViolations(sources: [String: String]) -> [String] {
        var violations: [String] = []
        guard let shared = sources[sharedPath] else {
            return ["共享卡片表面文件读不到（fail-closed）：\(sharedPath)"]
        }
        let sharedStripped = stripCommentsAndStrings(shared)
        for token in metricsTokens where !sharedStripped.contains(token) {
            violations.append("\(sharedPath) 指标定义不符：\(token)")
        }
        guard let home = sources[homeHeaderPath] else {
            violations.append("首页布局常量文件读不到（fail-closed）：\(homeHeaderPath)")
            return violations
        }
        let homeStripped = stripCommentsAndStrings(home)
        for token in homeLayoutTokens where !homeStripped.contains(token) {
            violations.append("\(homeHeaderPath) 首页间距不再是 16：\(token)")
        }
        return violations
    }

    // MARK: - 曲目行单层卡片守卫（2026-12-18）

    /// 曲目行行壳（唯一卡片表面由宿主 .libraryCardSurface() 提供，行壳不得再叠内底）
    static let trackRowViewPath = "TingFi/Views/Player/TrackRowView.swift"
    /// 曲目行内容层（标题复用首页分区标题 helper，艺人副标题 subheadline；无行底色扩展）
    static let trackRowLabelPath = "TingFi/Views/Player/TrackRowLabel.swift"
    /// 帮助页演示（唯一残留的行底色调用已清理）
    static let guideDemoPath = "TingFi/Views/Utility/GuideDemoLibraryScreens.swift"
    /// 行壳/演示禁用的内底扩展名
    static let forbiddenHighlightToken = "trackRowHighlight"
    /// TrackRowLabel 不得残留的内底符号
    static let forbiddenLabelTokens: [String] = ["func trackRowHighlight", "highlightOpacity"]
    /// TrackRowLabel 必须复用的标题字体与副标题字号 token
    static let requiredLabelTokens: [String] = ["responsiveSectionTitleFont()", ".font(.subheadline)"]

    /// 守卫 5：曲目行不再叠内层行底色（trackRowHighlight 已删除）、标题/艺人层级与首页一致
    static func trackRowStyleViolations(sources: [String: String]) -> [String] {
        var violations: [String] = []

        if let rowView = sources[trackRowViewPath] {
            if stripCommentsAndStrings(rowView).contains(forbiddenHighlightToken) {
                violations.append("\(trackRowViewPath) 仍出现 \(forbiddenHighlightToken) → 行壳不得再叠内层行底色")
            }
        } else {
            violations.append("曲目行壳文件读不到（fail-closed）：\(trackRowViewPath)")
        }

        if let label = sources[trackRowLabelPath] {
            let stripped = stripCommentsAndStrings(label)
            for token in forbiddenLabelTokens where stripped.contains(token) {
                violations.append("\(trackRowLabelPath) 仍残留 \(token) → 行底色扩展须删除")
            }
            for token in requiredLabelTokens where !stripped.contains(token) {
                violations.append("\(trackRowLabelPath) 缺少 \(token) → 标题须复用首页 helper、艺人须用 subheadline")
            }
        } else {
            violations.append("曲目行内容层文件读不到（fail-closed）：\(trackRowLabelPath)")
        }

        guard let guide = sources[guideDemoPath] else {
            violations.append("帮助页演示文件读不到（fail-closed）：\(guideDemoPath)")
            return violations
        }
        if stripCommentsAndStrings(guide).contains(forbiddenHighlightToken) {
            violations.append("\(guideDemoPath) 仍出现 \(forbiddenHighlightToken) → 演示行壳不得再叠内层行底色")
        }
        return violations
    }
}
// SCAN-END

private enum LibraryCardStyleFixture {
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

struct LibraryCardStyleContractTests {
    @Test("守卫 1：共享卡片表面文件存在且表面 token 齐全")
    func sharedSurfaceHasUniqueTokens() throws {
        let sources = try LibraryCardStyleFixture.loadSwiftSources()
        let violations = LibraryCardStyleContract.sharedSurfaceViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 2：主界面 + TrackListView + ArtistsScreen 都接入 .libraryCardSurface()")
    func consumersUseSharedSurface() throws {
        let sources = try LibraryCardStyleFixture.loadSwiftSources()
        let violations = LibraryCardStyleContract.consumerViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 3：曲库视图不再手写 raw 卡片表面")
    func libraryViewsHaveNoRawCardSurface() throws {
        let sources = try LibraryCardStyleFixture.loadSwiftSources()
        let violations = LibraryCardStyleContract.rawCardViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 4：LibraryCardMetrics 四值 = 16 / 16 / 20 / 16 且与首页同源")
    func libraryCardMetricsMatchHomeLayout() throws {
        let sources = try LibraryCardStyleFixture.loadSwiftSources()
        let violations = LibraryCardStyleContract.metricsViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("守卫 5：曲目行单层卡片、行壳/演示无 trackRowHighlight、标题复用首页字体")
    func trackRowHasSingleCardSurface() throws {
        let sources = try LibraryCardStyleFixture.loadSwiftSources()
        let violations = LibraryCardStyleContract.trackRowStyleViolations(sources: sources)
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }
}

// MARK: - 自证（合成输入必红/必绿）

struct LibraryCardStyleSelfProofTests {
    private let sharedPath = LibraryCardStyleContract.sharedPath
    private let homePath = LibraryCardStyleContract.homeHeaderPath

    private func consumerSources(entry: String = ".libraryCardSurface()") -> [String: String] {
        var map: [String: String] = [:]
        for path in LibraryCardStyleContract.consumerPaths {
            map[path] = "struct V: View { var body: some View { Text(\"x\")\(entry) } }"
        }
        return map
    }

    @Test("自证：共享表面 token 齐全 ⇒ 绿；缺 token / 仅注释里有 / 文件缺失 ⇒ 红")
    func syntheticSharedSurfaceTokens() {
        let good = """
        struct LibraryCardSurface: ViewModifier {
            @Environment(\\.appAccentColor) private var accentColor
            func body(content: Content) -> some View {
                content
                    .background(RoundedRectangle(cornerRadius: DesignTokens.radius12).fill(.ultraThinMaterial).opacity(0.8))
                    .cornerRadius(DesignTokens.radius12)
                    .shadow(color: accentColor.opacity(0.15), radius: 4, x: 0, y: 2)
            }
        }
        extension View {
            func libraryCardSurface() -> some View { modifier(LibraryCardSurface()) }
        }
        """
        #expect(LibraryCardStyleContract.sharedSurfaceViolations(sources: [sharedPath: good]).isEmpty)

        let missingOpacity = good.replacingOccurrences(of: "opacity(0.8)", with: "opacity(0.7)")
        #expect(!LibraryCardStyleContract.sharedSurfaceViolations(sources: [sharedPath: missingOpacity]).isEmpty)

        let commentedOnly = good.replacingOccurrences(of: ".opacity(0.8)", with: "// .opacity(0.8)")
        #expect(!LibraryCardStyleContract.sharedSurfaceViolations(sources: [sharedPath: commentedOnly]).isEmpty)

        #expect(!LibraryCardStyleContract.sharedSurfaceViolations(sources: [:]).isEmpty)
    }

    @Test("自证：消费文件缺 .libraryCardSurface() / 仅注释里有 / 文件缺失 ⇒ 红")
    func syntheticConsumers() {
        #expect(LibraryCardStyleContract.consumerViolations(sources: consumerSources()).isEmpty)

        let missing = consumerSources(entry: "")
        #expect(!LibraryCardStyleContract.consumerViolations(sources: missing).isEmpty)

        let commented = consumerSources(entry: " // .libraryCardSurface()")
        #expect(!LibraryCardStyleContract.consumerViolations(sources: commented).isEmpty)

        var oneMissing = consumerSources()
        oneMissing.removeValue(forKey: LibraryCardStyleContract.consumerPaths[1])
        let violations = LibraryCardStyleContract.consumerViolations(sources: oneMissing)
        #expect(violations.count == 1)
        #expect(violations.first?.contains("TrackListView.swift") == true)
    }

    @Test("自证：raw 0.7 / 多行 0.8 材质底与重复阴影 ⇒ 红；胶囊材质、注释、字符串、搜索页豁免 ⇒ 绿")
    func syntheticRawCards() {
        let consumer = LibraryCardStyleContract.consumerPaths[1]

        let clean = """
        VStack { Text("x") }
            .libraryCardSurface()
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().fill(.ultraThinMaterial).opacity(0.6))
        """
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [consumer: clean]).isEmpty)

        let raw07 = """
        Text("x")
            .background(RoundedRectangle(cornerRadius: DesignTokens.radius12).fill(.ultraThinMaterial).opacity(0.7))
        """
        let v07 = LibraryCardStyleContract.rawCardViolations(sources: [consumer: raw07])
        #expect(v07.count == 1)
        #expect(v07.first?.contains("TrackListView.swift") == true)

        let raw08 = """
        Text("x")
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(.ultraThinMaterial)
                    .opacity(0.8)
            )
        """
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [consumer: raw08]).count == 1)

        let rawShadow = """
        Text("x")
            .libraryCardSurface()
            .shadow(color: accentColor.opacity(0.15), radius: 4, x: 0, y: 2)
        """
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [consumer: rawShadow]).count == 1)

        let commented = """
        // .background(RoundedRectangle(cornerRadius: DesignTokens.radius12).fill(.ultraThinMaterial).opacity(0.7))
        Text("shadow(color: accentColor.opacity(0.15), radius: 4)")
            .libraryCardSurface()
        """
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [consumer: commented]).isEmpty)

        // TingFi/Views/Library 下其余文件同样在守卫范围
        let otherLibrary = "TingFi/Views/Library/SomeList.swift"
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [otherLibrary: raw07]).count == 1)

        // TingFi/Views/Library 之外的未纳入文件不误报
        let otherDir = "TingFi/Views/Player/SomePlayerView.swift"
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [otherDir: raw07]).isEmpty)

        // 本批明确不做的搜索页豁免
        let search = "TingFi/Views/Library/SearchResultsViews.swift"
        #expect(LibraryCardStyleContract.rawCardViolations(sources: [search: raw07]).isEmpty)
    }

    @Test("自证：指标定义正确 ⇒ 绿；四值有一个错 / 首页间距不是 16 / 文件缺失 ⇒ 红")
    func syntheticMetrics() {
        let goodShared = """
        enum LibraryCardMetrics {
            static let outerHorizontalMargin = LibraryHomeLayout.contentPadding
            static let rowSpacing = LibraryHomeLayout.rowSpacing
            static let innerHorizontalPadding = DesignTokens.space20
            static let innerVerticalPadding = DesignTokens.space16
        }
        """
        let goodHome = """
        enum LibraryHomeLayout {
            static let rowSpacing = DesignTokens.space16
            static let contentPadding = DesignTokens.space16
        }
        """
        let good = [sharedPath: goodShared, homePath: goodHome]
        #expect(LibraryCardStyleContract.metricsViolations(sources: good).isEmpty)

        let wrongInner = goodShared.replacingOccurrences(
            of: "static let innerHorizontalPadding = DesignTokens.space20",
            with: "static let innerHorizontalPadding = DesignTokens.space16"
        )
        #expect(!LibraryCardStyleContract.metricsViolations(
            sources: [sharedPath: wrongInner, homePath: goodHome]
        ).isEmpty)

        let wrongVertical = goodShared.replacingOccurrences(
            of: "static let innerVerticalPadding = DesignTokens.space16",
            with: "static let innerVerticalPadding = DesignTokens.space12"
        )
        #expect(!LibraryCardStyleContract.metricsViolations(
            sources: [sharedPath: wrongVertical, homePath: goodHome]
        ).isEmpty)

        let wrongHome = goodHome.replacingOccurrences(
            of: "static let contentPadding = DesignTokens.space16",
            with: "static let contentPadding = DesignTokens.space8"
        )
        #expect(!LibraryCardStyleContract.metricsViolations(
            sources: [sharedPath: goodShared, homePath: wrongHome]
        ).isEmpty)

        #expect(!LibraryCardStyleContract.metricsViolations(sources: [homePath: goodHome]).isEmpty)
        #expect(!LibraryCardStyleContract.metricsViolations(sources: [sharedPath: goodShared]).isEmpty)
    }

    @Test("自证：曲目行单层卡片合规 ⇒ 绿；注入 trackRowHighlight / 缺 helper / 用错字号 / 文件缺失 ⇒ 红")
    func syntheticTrackRowStyle() {
        let viewPath = LibraryCardStyleContract.trackRowViewPath
        let labelPath = LibraryCardStyleContract.trackRowLabelPath
        let guidePath = LibraryCardStyleContract.guideDemoPath

        func goodSources(
            rowView: String = "struct TrackRowView { var body: some View { TrackRowLabel().libraryCardSurface() } }",
            label: String = "struct TrackRowLabel { var body: some View { Text(t).responsiveSectionTitleFont(); Text(a).font(.subheadline) } }",
            guide: String = "struct GuideDemo { var body: some View { TrackRowLabel() } }"
        ) -> [String: String] {
            [viewPath: rowView, labelPath: label, guidePath: guide]
        }

        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: goodSources()).isEmpty)

        // 行壳叠回内底 ⇒ 红
        let rowWithHighlight = goodSources(rowView: "struct TrackRowView { var body: some View { TrackRowLabel().trackRowHighlight(accent: .blue) } }")
        let rowViolations = LibraryCardStyleContract.trackRowStyleViolations(sources: rowWithHighlight)
        #expect(rowViolations.count == 1)
        #expect(rowViolations.first?.contains("TrackRowView.swift") == true)

        // 演示叠回内底 ⇒ 红
        let guideWithHighlight = goodSources(guide: "struct GuideDemo { var body: some View { TrackRowLabel().trackRowHighlight(accent: .blue) } }")
        let guideViolations = LibraryCardStyleContract.trackRowStyleViolations(sources: guideWithHighlight)
        #expect(guideViolations.count == 1)
        #expect(guideViolations.first?.contains("GuideDemoLibraryScreens.swift") == true)

        // 内容层残留扩展 / highlightOpacity，或标题未复用 helper、艺人字号回退 body ⇒ 红
        let labelLeak = goodSources(label: "struct TrackRowLabel { var body: some View { Text(t).responsiveSectionTitleFont(); Text(a).font(.subheadline) } }; extension View { func trackRowHighlight(accent: Color) {} }; let highlightOpacity = 0.12")
        let labelLeakViolations = LibraryCardStyleContract.trackRowStyleViolations(sources: labelLeak)
        #expect(labelLeakViolations.count == 2) // 两个禁用 token 各一条：func trackRowHighlight / highlightOpacity
        #expect(labelLeakViolations.allSatisfy { $0.contains("TrackRowLabel.swift") })

        let labelOldTitle = goodSources(label: "struct TrackRowLabel { var body: some View { Text(t).font(.title3); Text(a).font(.subheadline) } }")
        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: labelOldTitle).count == 1)

        let labelOldArtist = goodSources(label: "struct TrackRowLabel { var body: some View { Text(t).responsiveSectionTitleFont(); Text(a).font(.body) } }")
        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: labelOldArtist).count == 1)

        // 仅注释/字符串里出现违禁串 ⇒ 绿（剥注释与字符串）
        let commented = goodSources(
            rowView: "// .trackRowHighlight(accent: .blue)\nstruct TrackRowView { var body: some View { TrackRowLabel().libraryCardSurface() } }",
            guide: "struct GuideDemo { var body: some View { Text(\"trackRowHighlight\") } }"
        )
        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: commented).isEmpty)

        // 任一文件缺失 ⇒ 红（fail-closed）
        var missingRow = goodSources()
        missingRow.removeValue(forKey: viewPath)
        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: missingRow).count == 1)

        var missingLabel = goodSources()
        missingLabel.removeValue(forKey: labelPath)
        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: missingLabel).count == 1)

        var missingGuide = goodSources()
        missingGuide.removeValue(forKey: guidePath)
        #expect(LibraryCardStyleContract.trackRowStyleViolations(sources: missingGuide).count == 1)
    }
}
