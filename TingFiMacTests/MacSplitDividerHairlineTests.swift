//
//  MacSplitDividerHairlineTests.swift
//  TingFiMacTests
//
//  主窗列分隔线接管（MacSplitDividerNormalizer.ProbeView）：
//  只验证「命中的列分隔视图 alpha=0 / 其余不动 / 离窗与 restore 还原 / 不碰分栏层级」。
//  可见细线已改由 SwiftUI 绘制（MacLibraryView+Layout 的 macColumnHairline），
//  AppKit 侧不再有 overlay，所以这里不再有 overlay 几何 / 跟帧 / 颜色用例。
//
//  生产实现：TingFi/Mac/MacSplitDividerNormalizer.swift（不复制逻辑）。
//  夹具走真实 AppKit：NSSplitViewController 三栏 ⇒ splitView.subviews 里有
//  非 arranged 的 NSSplitDividerView（实测 5pt 热区），与 SwiftUI NavigationSplitView 一致。
//
//  每条断言对应的「改坏方式」见对应用例注释。
//

import AppKit
import XCTest

@MainActor
final class MacSplitDividerHairlineTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
    }

    private struct DividerFixture {
        let window: NSWindow
        let splitView: NSSplitView
        let probe: MacSplitDividerNormalizer.ProbeView
        /// 内容列右侧的分隔视图（minX ≈ 627，宽 5pt）
        let contentDivider: NSView
        /// 侧栏边界的分隔视图（minX ≈ 298，判据必须跳过）
        let sidebarDivider: NSView
    }

    /// 900×900、三栏（300 / 328 / 267）：两个真实 NSSplitDividerView。
    private func makeFixture() -> DividerFixture {
        let controller = NSSplitViewController()
        controller.splitView.isVertical = true
        controller.splitView.dividerStyle = .thin

        for width in [CGFloat(300), 328, 267] {
            let column = NSViewController()
            column.view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 900))
            let item = NSSplitViewItem(viewController: column)
            item.minimumThickness = 100
            controller.addSplitViewItem(item)
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 900),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        MacTestSupport.hideFromScreen(window)
        window.contentViewController = controller
        window.orderFront(nil)
        window.layoutIfNeeded()
        pump(0.1)
        // 每个用例都会造一个新夹具窗口；不显式收掉会泄漏，跑测期间多个 900×900
        // 窗口同时「在屏」（alpha=0 看不见，但仍是 window server 资源）。
        addTeardownBlock { window.orderOut(nil) }

        let splitView = controller.splitView
        let arranged = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
        let dividers = splitView.subviews.filter { !arranged.contains(ObjectIdentifier($0)) }
        XCTAssertEqual(dividers.count, 2, "夹具应有 2 条 NSSplitDividerView（侧栏边界 + 内容列）")

        let sorted = dividers.sorted { $0.frame.minX < $1.frame.minX }
        let sidebar = sorted.first ?? NSView()
        let content = sorted.last ?? NSView()
        XCTAssertGreaterThan(content.frame.width, 0, "内容列分隔视图有宽度")
        XCTAssertLessThanOrEqual(content.frame.width, MacSplitDividerPolicy.maxDividerWidth, "内容列分隔视图是 ≤6pt 的细热区")

        let probe = MacSplitDividerNormalizer.ProbeView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        return DividerFixture(
            window: window,
            splitView: splitView,
            probe: probe,
            contentDivider: content,
            sidebarDivider: sidebar
        )
    }

    private func normalize(_ fixture: DividerFixture) {
        fixture.probe.normalize(splitView: fixture.splitView)
    }

    // MARK: - 1. 黑线被拦住

    /// 改坏方式：去掉 `subview.alphaValue = 0` → divider 仍是 1，断言变红。
    func testMatchedDividerAlphaBecomesZero() {
        let fixture = makeFixture()
        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "夹具初始 alpha 为 1")

        normalize(fixture)

        XCTAssertEqual(fixture.contentDivider.alphaValue, 0, accuracy: 1e-9, "命中的分隔视图 alpha 必须置 0（黑线不绘制）")
    }

    /// 改坏方式：每次 normalize 都把当前 alpha 当原值记录（不在 managedDividers 里查旧条目）
    /// → restore 无法还原成 1，断言变红。
    func testRepeatedNormalizeKeepsAlphaZeroAndOriginal() {
        let fixture = makeFixture()

        for _ in 0 ..< 3 {
            normalize(fixture)
            XCTAssertEqual(fixture.contentDivider.alphaValue, 0, accuracy: 1e-9, "重复 normalize 仍为 0")
        }

        fixture.probe.restore()
        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "原 alpha 只在首次接管时记录（restore 还原为 1）")
    }

    // MARK: - 2. restore / 离窗还原

    /// 改坏方式：restore 不还原 alpha → 断言变红。
    func testRestoreRevertsAlpha() {
        let fixture = makeFixture()
        normalize(fixture)
        XCTAssertEqual(fixture.contentDivider.alphaValue, 0, accuracy: 1e-9, "前置：已接管")

        fixture.probe.restore()

        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "restore 还原原始 alpha")
    }

    /// 改坏方式：删掉 `viewDidMoveToWindow` 里 `window == nil → restore()` 的兜底
    /// → 离开窗口后 alpha 仍是 0，断言变红。
    func testLeavingWindowRestoresAlpha() {
        let fixture = makeFixture()

        // 入窗后才走 viewDidMoveToWindow：probe 挂到 split view（1×1 在 x=0，不命中判据）
        fixture.probe.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        fixture.splitView.addSubview(fixture.probe)
        pump(0.1)
        XCTAssertEqual(fixture.contentDivider.alphaValue, 0, accuracy: 1e-9, "入窗后接管内容列分隔线")

        fixture.probe.removeFromSuperview()
        pump(0.1)

        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "离开窗口还原原 alpha")
    }

    /// 改坏方式：只置 0 不回收（不再命中判据也不还原）→ 宽度改大后 alpha 仍为 0，断言变红。
    func testDividerLeavingPolicyIsRestored() {
        let fixture = makeFixture()
        normalize(fixture)
        XCTAssertEqual(fixture.contentDivider.alphaValue, 0, accuracy: 1e-9, "前置：已接管")

        // 变成宽手柄（> 6pt）：不再是本文件管的分隔线
        fixture.contentDivider.frame.size.width = 12
        normalize(fixture)

        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "不再命中判据时还原 alpha")
    }

    // MARK: - 3. 判据边界 / 只碰内容列

    /// 改坏方式：漏掉 `width > 0` 或把上限写成 6.5 / 阈值写成 299 → 任一边界断言变红。
    func testPolicyBoundaries() {
        // minX 边界：299 不碰，300 碰
        XCTAssertFalse(MacSplitDividerPolicy.shouldNormalize(minX: 299, width: 5), "minX 299 < 300 跳过（侧栏边界）")
        XCTAssertTrue(MacSplitDividerPolicy.shouldNormalize(minX: 300, width: 5), "minX 300 命中")

        // width 边界：0 不碰、6 碰、6.5 不碰
        XCTAssertFalse(MacSplitDividerPolicy.shouldNormalize(minX: 628, width: 0), "width 0 跳过")
        XCTAssertTrue(MacSplitDividerPolicy.shouldNormalize(minX: 628, width: 6), "width 6 命中（上限含等号）")
        XCTAssertFalse(MacSplitDividerPolicy.shouldNormalize(minX: 628, width: 6.5), "width 6.5 跳过（手柄交系统）")
    }

    /// 改坏方式：去掉循环里的判据调用（见分隔视图就接管）→ 侧栏边界线被接管，断言变红。
    func testSidebarBoundaryDividerIsLeftAlone() {
        let fixture = makeFixture()
        normalize(fixture)

        XCTAssertEqual(fixture.sidebarDivider.alphaValue, 1, accuracy: 1e-9, "侧栏边界线不归本文件管（alpha 不变）")
    }

    // MARK: - 4. 不碰分栏层级 / 栏位不重叠（2026-12-08「列表穿到侧栏下面」回归）

    /// 改坏方式：在这里 addSubview / 改 arranged 视图 → subviews 数量 / frame 断言变红。
    func testNormalizeDoesNotMutateSplitViewHierarchy() {
        let fixture = makeFixture()
        let beforeCount = fixture.splitView.subviews.count
        let beforeFrames = fixture.splitView.arrangedSubviews.map(\.frame)
        XCTAssertEqual(beforeFrames.count, 3, "前置：三栏夹具")

        normalize(fixture)

        XCTAssertEqual(
            fixture.splitView.subviews.count,
            beforeCount,
            "normalize 不得增删分栏子视图（只写 alpha，不碰视图层级）"
        )
        for (index, frame) in fixture.splitView.arrangedSubviews.map(\.frame).enumerated() {
            XCTAssertEqual(frame.minX, beforeFrames[index].minX, accuracy: 0.001, "第 \(index) 栏 minX 不变")
            XCTAssertEqual(frame.width, beforeFrames[index].width, accuracy: 0.001, "第 \(index) 栏 width 不变")
            XCTAssertEqual(frame.height, beforeFrames[index].height, accuracy: 0.001, "第 \(index) 栏 height 不变")
        }
    }

    /// 用户要的保障：normalize + 三次 adjustSubviews + 一次拖分隔条后，
    /// 各栏永不重叠、全在 bounds 内，列表栏始终在侧栏右侧。
    func testPanesDoNotOverlap() {
        let fixture = makeFixture()
        normalize(fixture)

        for _ in 0 ..< 3 {
            fixture.splitView.adjustSubviews()
            pump(0.02)
        }
        fixture.splitView.setPosition(700, ofDividerAt: 1)
        pump(0.1)

        let panes = fixture.splitView.arrangedSubviews
        XCTAssertEqual(panes.count, 3, "三栏夹具")
        let bounds = fixture.splitView.bounds
        for (index, pane) in panes.enumerated() {
            XCTAssertGreaterThan(pane.frame.width, 0, "第 \(index) 栏有宽度")
            XCTAssertGreaterThanOrEqual(pane.frame.minX, bounds.minX - 0.01, "第 \(index) 栏不越出左边界")
            XCTAssertLessThanOrEqual(pane.frame.maxX, bounds.maxX + 0.01, "第 \(index) 栏不越出右边界")
        }
        for index in 0 ..< (panes.count - 1) {
            let left = panes[index].frame
            let right = panes[index + 1].frame
            XCTAssertLessThanOrEqual(
                left.maxX,
                right.minX + 0.01,
                "相邻两栏不得重叠（第 \(index) 栏 maxX=\(left.maxX) vs 第 \(index + 1) 栏 minX=\(right.minX)）"
            )
        }
        // 用户反馈的原话：「列表栏穿到左侧栏下面去了」。
        XCTAssertGreaterThanOrEqual(
            panes[1].frame.minX,
            panes[0].frame.maxX - 0.01,
            "列表栏 minX >= 侧栏 maxX"
        )
    }
}

// MARK: - 细分隔线样式契约（2026-12-24 用户：「列线画到顶」「歌词与播放控制之间的分隔线要和其他线一样」）

extension MacSplitDividerHairlineTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 列分隔线在玻璃模式（内容铺满整窗）下必须画到窗顶：
    /// 否则只在正文安全区内起笔，标题栏 / 工具栏那一截断开。
    func testColumnHairlineReachesWindowTop() throws {
        let layout = try source("TingFi/Mac/MacLibraryView+Layout.swift")
        XCTAssertTrue(layout.contains(".ignoresSafeArea(.container, edges: .top)"), "列分隔线忽略顶部安全区 → 画到窗顶")
        XCTAssertTrue(layout.contains("MacHairlineSpec.color(for: colorScheme)"), "列分隔线颜色走 MacHairlineSpec 唯一口径")
        XCTAssertTrue(layout.contains("MacHairlineSpec.thickness"), "列分隔线宽度走 MacHairlineSpec 唯一口径")
        XCTAssertFalse(
            layout.contains(".offset(x: 0.5)"),
            "不再 offset 到列边界上：越界半条会被 detail 栏盖掉，竖线只剩 0.5pt 可见（比横线细一半）"
        )
    }

    /// 播放区与歌词之间的分隔条：不再是一条 6pt 灰带，改为与其他分隔线同规格的 1pt 发丝线；
    /// 拖动命中区（18pt）保持不变。
    func testLyricsResizeHandleUsesSharedHairline() throws {
        let player = try source("TingFi/Mac/MacPlayerView.swift")
        XCTAssertTrue(player.contains("MacHorizontalHairline()"), "歌词分隔条走共享发丝线")
        XCTAssertFalse(player.contains("Color.gray.opacity(0.12)"), "不再画 6pt 灰带")
        XCTAssertFalse(player.contains("lyricsResizeBarHeight"), "6pt 视觉细条常量一并删除")
        XCTAssertTrue(player.contains(".frame(height: Self.lyricsResizeHitHeight)"), "命中区仍为 18pt，拖动不受影响")
    }

    /// 发丝线唯一样式：1pt、亮色黑 10% / 暗色白 10%。
    func testHairlineSpecIsSingleSource() throws {
        let appearance = try source("TingFi/Mac/MacAppearance.swift")
        XCTAssertTrue(appearance.contains("enum MacHairlineSpec"), "发丝线量值唯一命名入口")
        XCTAssertTrue(appearance.contains("static let thickness: CGFloat = 1"), "线宽 1pt")
        XCTAssertTrue(appearance.contains("Color.white.opacity(0.10)"), "暗色外观白 10%")
        XCTAssertTrue(appearance.contains("Color.black.opacity(0.10)"), "亮色外观黑 10%")
    }
}
