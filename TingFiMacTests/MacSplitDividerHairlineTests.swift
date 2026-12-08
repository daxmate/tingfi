//
//  MacSplitDividerHairlineTests.swift
//  TingFiMacTests
//
//  主窗列分隔线接管（MacSplitDividerNormalizer.ProbeView）：
//  黑线 alpha=0 + 表线同款 1pt / 白 10% overlay，几何按 2x 像素对齐、不抢鼠标。
//  生产实现：TingFi/Mac/MacSplitDividerNormalizer.swift（不复制逻辑）。
//
//  ⚠️ 2026-12-08 第四版起 overlay 挂在 **window.contentView**（不再 addSubview 到 NSSplitView，
//  也不再在 layout / frameDidChange 回调里同步改层级），挂载/移除是异步的 → 用例统一走
//  `normalize(fixture)`（内部 pump 一次 runloop）并从 contentView 找 overlay。
//  同时新增「分栏层级不变 / 栏位不重叠」断言，锁住「列表穿到侧栏下面」的回归。
//
//  夹具走真实 AppKit：NSSplitViewController 三栏 ⇒ splitView.subviews 里有
//  非 arranged 的 NSSplitDividerView（实测 5pt 热区、线只占中间 1pt），
//  与 SwiftUI NavigationSplitView 下的结构一致。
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
        window.contentViewController = controller
        window.orderFront(nil)
        window.layoutIfNeeded()
        pump(0.1)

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

    /// overlay 挂在窗口 contentView 上（不再进 splitView.subviews），所以统一从 contentView 找。
    private func hairlines(in splitView: NSSplitView) -> [MacSplitDividerHairlineView] {
        guard let contentView = splitView.window?.contentView else { return [] }
        return contentView.subviews.compactMap { $0 as? MacSplitDividerHairlineView }
    }

    /// normalize + pump 一次 runloop：overlay 的挂载/移除是异步的（不在 layout 回调里写视图树）。
    private func normalize(_ fixture: DividerFixture) {
        fixture.probe.normalize(splitView: fixture.splitView, scale: 2)
        pump(0.05)
    }

    /// 分隔视图换算到 contentView 的 rect（overlay 就活在这个坐标系里）。
    private func dividerRectInContent(_ fixture: DividerFixture) throws -> NSRect {
        let contentView = try XCTUnwrap(fixture.splitView.window?.contentView)
        return fixture.splitView.convert(fixture.contentDivider.frame, to: contentView)
    }

    // MARK: - 1. 黑线被拦住

    /// 改坏方式：去掉 `subview.alphaValue = 0` → divider 仍是 1，断言变红。
    func testMatchedDividerAlphaBecomesZero() {
        let fixture = makeFixture()
        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "夹具初始 alpha 为 1")

        normalize(fixture)

        XCTAssertEqual(fixture.contentDivider.alphaValue, 0, accuracy: 1e-9, "命中的分隔视图 alpha 必须置 0（黑线不绘制）")
    }

    // MARK: - 2. overlay 唯一且幂等

    /// 改坏方式：每次 normalize 都新建 overlay（不先查 managedDividers）→ 调用 3 次后 3 条，断言变红。
    func testOverlayIsUniqueAcrossRepeatedNormalize() {
        let fixture = makeFixture()

        normalize(fixture)
        XCTAssertEqual(hairlines(in: fixture.splitView).count, 1, "首次 normalize 恰有 1 条 overlay")

        for _ in 0 ..< 2 {
            normalize(fixture)
        }
        XCTAssertEqual(hairlines(in: fixture.splitView).count, 1, "重复 normalize 不得叠加 overlay")
    }

    // MARK: - 3. overlay 几何（1pt / 满高 / 居中 / 像素对齐）

    /// 改坏方式：把 thickness 改成 2 或去掉 `(midX * scale).rounded() / scale` 量化 → 宽度/像素列断言变红。
    func testOverlayGeometryMatchesTableRowHairline() throws {
        let fixture = makeFixture()
        normalize(fixture)
        let dividerRect = try dividerRectInContent(fixture)

        let overlays = hairlines(in: fixture.splitView)
        XCTAssertEqual(overlays.count, 1, "应有 1 条 overlay")
        guard let overlay = overlays.first else { return }

        XCTAssertEqual(overlay.frame.width, 1, accuracy: 1e-6, "线宽 = 1pt（表格行线 2px @2x）")
        XCTAssertEqual(overlay.frame.height, dividerRect.height, accuracy: 1e-6, "高度 = 分隔视图高度（contentView 坐标）")
        XCTAssertEqual(overlay.frame.minY, dividerRect.minY, accuracy: 1e-6, "垂直起点对齐分隔视图")
        XCTAssertLessThanOrEqual(abs(overlay.frame.midX - dividerRect.midX), 0.5, "中心 = 热区中心（±0.5pt）")

        let leftPixel = overlay.frame.minX * 2
        let rightPixel = overlay.frame.maxX * 2
        XCTAssertEqual(leftPixel, leftPixel.rounded(), accuracy: 1e-6, "2x 下左边缘落在整数像素列")
        XCTAssertEqual(rightPixel, rightPixel.rounded(), accuracy: 1e-6, "2x 下右边缘落在整数像素列")
        XCTAssertEqual(rightPixel - leftPixel, 2, accuracy: 1e-6, "2x 下正好 2px，不糊边")
    }

    /// 改坏方式：不量化中心 x（直接用 divider.midX）→ 半像素中心会让边缘落在 .5 像素，断言变红。
    func testOverlayPixelAlignsHalfPointDividerCenter() throws {
        let fixture = makeFixture()
        // 真实热区中心 629.5（2x 下 1259）；再挪 0.25pt → 1259.5px，不量化就会糊边
        fixture.contentDivider.frame = fixture.contentDivider.frame.offsetBy(dx: 0.25, dy: 0)
        normalize(fixture)
        let dividerRect = try dividerRectInContent(fixture)

        guard let overlay = hairlines(in: fixture.splitView).first else {
            return XCTFail("应有 1 条 overlay")
        }
        let leftPixel = overlay.frame.minX * 2
        let rightPixel = overlay.frame.maxX * 2
        XCTAssertEqual(leftPixel, leftPixel.rounded(), accuracy: 1e-6, "左边缘必须落在整数像素列")
        XCTAssertEqual(rightPixel, rightPixel.rounded(), accuracy: 1e-6, "右边缘必须落在整数像素列")
        XCTAssertLessThanOrEqual(
            abs(overlay.frame.midX - dividerRect.midX),
            0.5,
            "量化后中心仍贴住热区中心"
        )
    }

    // MARK: - 4. 不抢鼠标

    /// 改坏方式：删掉 `hitTest` 覆盖 → 命中自己的 subview，断言变红（拖动调宽会被 overlay 吃掉）。
    func testOverlayNeverInterceptsMouse() {
        let fixture = makeFixture()
        normalize(fixture)

        guard let overlay = hairlines(in: fixture.splitView).first else {
            return XCTFail("应有 1 条 overlay")
        }
        // NSView.hitTest 收的是 **superview 坐标**（overlay 现在挂 contentView），
        // 用 overlay.frame（同一坐标系）的中心点才是真正落在 overlay 内的取样点。
        let pointInContentView = NSPoint(x: overlay.frame.midX, y: overlay.frame.midY)
        XCTAssertTrue(overlay.frame.contains(pointInContentView), "取样点必须落在 overlay 内（否则断言无意义）")
        XCTAssertNil(overlay.hitTest(pointInContentView), "overlay 不得拦截鼠标")

        // 分栏的 hitTest 收 splitView 坐标：先换算再确认命中不会落到 overlay 上。
        let contentView = fixture.splitView.window?.contentView
        let pointInSplitView = contentView?.convert(pointInContentView, to: fixture.splitView) ?? pointInContentView
        XCTAssertFalse(fixture.splitView.hitTest(pointInSplitView) === overlay, "分栏命中测试不得落到 overlay 上")
    }

    // MARK: - 5. 颜色：暗色白 10% / 亮色黑 10%

    /// 改坏方式：opacity 改成 0.12 或把 dark/light 分支写反 → 通道/alpha 断言变红。
    func testOverlayColorMatchesTheme() throws {
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let light = try XCTUnwrap(NSAppearance(named: .aqua))

        let darkColor = try XCTUnwrap(MacSplitDividerHairlineView.resolvedColor(for: dark).usingColorSpace(.sRGB))
        XCTAssertEqual(darkColor.redComponent, 1, accuracy: 0.02, "暗色外观 = 白")
        XCTAssertEqual(darkColor.greenComponent, 1, accuracy: 0.02, "暗色外观 = 白")
        XCTAssertEqual(darkColor.blueComponent, 1, accuracy: 0.02, "暗色外观 = 白")
        XCTAssertEqual(darkColor.alphaComponent, 0.10, accuracy: 0.02, "alpha = 0.10（实测 0.096–0.099）")

        let lightColor = try XCTUnwrap(MacSplitDividerHairlineView.resolvedColor(for: light).usingColorSpace(.sRGB))
        XCTAssertEqual(lightColor.redComponent, 0, accuracy: 0.02, "亮色外观 = 黑")
        XCTAssertEqual(lightColor.greenComponent, 0, accuracy: 0.02, "亮色外观 = 黑")
        XCTAssertEqual(lightColor.blueComponent, 0, accuracy: 0.02, "亮色外观 = 黑")
        XCTAssertEqual(lightColor.alphaComponent, 0.10, accuracy: 0.02, "alpha = 0.10")
    }

    /// 改坏方式：不给 layer 写 backgroundColor（只留 wantsLayer）→ layer 颜色断言变红。
    func testOverlayLayerUsesResolvedHairlineColor() throws {
        let fixture = makeFixture()
        normalize(fixture)
        guard let overlay = hairlines(in: fixture.splitView).first else {
            return XCTFail("应有 1 条 overlay")
        }

        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        overlay.applyHairlineColor(for: dark)

        let layerColor = try XCTUnwrap(overlay.layer?.backgroundColor)
        let resolved = try XCTUnwrap(NSColor(cgColor: layerColor)?.usingColorSpace(.sRGB))
        XCTAssertEqual(resolved.redComponent, 1, accuracy: 0.02, "layer 背景 = 白（暗色外观）")
        XCTAssertEqual(resolved.alphaComponent, 0.10, accuracy: 0.02, "layer 背景 alpha = 0.10")
    }

    // MARK: - 6. restore 还原

    /// 改坏方式：restore 不还原 alpha 或不移除 overlay → 两条断言变红。
    func testRestoreRevertsAlphaAndRemovesOverlay() {
        let fixture = makeFixture()
        let originalAlpha = fixture.contentDivider.alphaValue
        normalize(fixture)
        XCTAssertEqual(hairlines(in: fixture.splitView).count, 1, "前置：overlay 已铺上")

        fixture.probe.restore()
        pump(0.05) // overlay 移除是异步的

        XCTAssertEqual(fixture.contentDivider.alphaValue, originalAlpha, accuracy: 1e-9, "restore 还原原始 alpha")
        XCTAssertTrue(hairlines(in: fixture.splitView).isEmpty, "restore 移除 overlay")
    }

    // MARK: - 7. 判据边界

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

    // MARK: - 8. overlay 跟着分隔视图走

    /// 改坏方式：删掉 `observeFrameChanges` 注册（只靠 probe.layout 重定位）→ overlay 停在旧 x，
    /// 与分隔视图中心差 70pt，断言变红；同时 activeFrameObserverCount 断言覆盖「挂上了」。
    func testOverlayFollowsDividerFrameChange() throws {
        let fixture = makeFixture()
        normalize(fixture)
        XCTAssertEqual(fixture.probe.activeFrameObserverCount, 1, "normalize 后应挂 1 个跟帧观察者")
        let beforeX = fixture.contentDivider.frame.minX

        // 拖动内容列分隔条：627 → ≈698（probe 自身 bounds 不变，收不到 layout）
        fixture.splitView.setPosition(700, ofDividerAt: 1)
        pump(0.2)

        XCTAssertGreaterThan(fixture.contentDivider.frame.minX, beforeX + 20, "前置：分隔视图确实移动了")
        guard let overlay = hairlines(in: fixture.splitView).first else {
            return XCTFail("应有 1 条 overlay")
        }
        // overlay 在 contentView 坐标，分隔视图在 splitView 坐标：换算后再比较
        let dividerRect = try dividerRectInContent(fixture)
        XCTAssertLessThanOrEqual(
            abs(overlay.frame.midX - dividerRect.midX),
            0.5,
            "overlay 中心必须跟着分隔视图中心走"
        )
        XCTAssertEqual(overlay.frame.width, 1, accuracy: 1e-6, "跟帧后仍是 1pt")
        let scale = fixture.window.backingScaleFactor
        let leftPixel = overlay.frame.minX * scale
        let rightPixel = overlay.frame.maxX * scale
        XCTAssertEqual(leftPixel, leftPixel.rounded(), accuracy: 1e-6, "跟帧后左边缘仍落在整数像素列")
        XCTAssertEqual(rightPixel, rightPixel.rounded(), accuracy: 1e-6, "跟帧后右边缘仍落在整数像素列")
    }

    /// 改坏方式：restore() / 回收条目不摘观察者 → 计数不减、且移动分隔视图会把 overlay 重新挂回，
    /// 两条断言都会变红。
    func testRestoreRemovesFrameObserver() {
        let fixture = makeFixture()
        normalize(fixture)
        XCTAssertEqual(hairlines(in: fixture.splitView).count, 1, "前置：overlay 已铺上")
        XCTAssertEqual(fixture.probe.activeFrameObserverCount, 1, "前置：跟帧观察者在位")

        fixture.probe.restore()
        XCTAssertEqual(fixture.probe.activeFrameObserverCount, 0, "restore 必须摘干净跟帧观察者")

        fixture.splitView.setPosition(700, ofDividerAt: 1)
        pump(0.2)

        XCTAssertTrue(hairlines(in: fixture.splitView).isEmpty, "restore 后移动分隔视图不得重新挂回 overlay")
        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "restore 后不得再被写回 alpha=0")
    }

    /// 改坏方式：删掉 `viewDidMoveToWindow` 里 `window == nil → restore()` 的兜底 → 离开窗口后
    /// 观察者仍在（计数 1）、alpha 仍是 0、overlay 还在，四条断言全部变红。
    func testLeavingWindowRestoresAndStopsObserving() {
        let fixture = makeFixture()
        let originalPosts = fixture.contentDivider.postsFrameChangedNotifications

        // 入窗后才走 viewDidMoveToWindow：probe 挂到 split view（1×1 在 x=0，不命中判据）
        fixture.probe.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        fixture.splitView.addSubview(fixture.probe)
        pump(0.1)
        XCTAssertEqual(hairlines(in: fixture.splitView).count, 1, "入窗后接管内容列分隔线")
        XCTAssertEqual(fixture.probe.activeFrameObserverCount, 1, "入窗后挂 1 个跟帧观察者")

        fixture.probe.removeFromSuperview()
        pump(0.1)

        XCTAssertEqual(fixture.probe.activeFrameObserverCount, 0, "离开窗口必须摘干净跟帧观察者")
        XCTAssertEqual(fixture.contentDivider.alphaValue, 1, accuracy: 1e-9, "离开窗口还原原 alpha")
        XCTAssertTrue(hairlines(in: fixture.splitView).isEmpty, "离开窗口移除 overlay")
        XCTAssertEqual(
            fixture.contentDivider.postsFrameChangedNotifications,
            originalPosts,
            "离开窗口把 postsFrameChangedNotifications 还原为原值"
        )
    }

    /// 改坏方式：去掉循环里的判据调用（见分隔视图就接管）→ 侧栏 0.5/5pt 线被接管，断言变红。
    func testSidebarBoundaryDividerIsLeftAlone() {
        let fixture = makeFixture()
        normalize(fixture)

        XCTAssertEqual(fixture.sidebarDivider.alphaValue, 1, accuracy: 1e-9, "侧栏边界线不归本文件管（alpha 不变）")
        let overlays = hairlines(in: fixture.splitView)
        XCTAssertEqual(overlays.count, 1, "只给内容列加 overlay")
        XCTAssertFalse(
            overlays.contains { abs($0.frame.midX - fixture.sidebarDivider.frame.midX) <= 1 },
            "侧栏边界处不得出现 overlay"
        )
    }

    // MARK: - 9. 不碰分栏层级 / 栏位不重叠（2026-12-08「列表穿到侧栏下面」回归）

    /// 改坏方式：把 overlay 改回 addSubview 到 splitView（或任何写分栏子视图的代码）
    /// → subviews 数量 / arranged frame / superview 断言变红。
    func testNormalizeDoesNotMutateSplitViewHierarchy() throws {
        let fixture = makeFixture()
        let beforeCount = fixture.splitView.subviews.count
        let beforeFrames = fixture.splitView.arrangedSubviews.map(\.frame)
        XCTAssertEqual(beforeFrames.count, 3, "前置：三栏夹具")

        normalize(fixture)

        XCTAssertEqual(
            fixture.splitView.subviews.count,
            beforeCount,
            "normalize 不得增删分栏子视图（overlay 不挂在 NSSplitView 上）"
        )
        for (index, frame) in fixture.splitView.arrangedSubviews.map(\.frame).enumerated() {
            XCTAssertEqual(frame.minX, beforeFrames[index].minX, accuracy: 0.001, "第 \(index) 栏 minX 不变")
            XCTAssertEqual(frame.width, beforeFrames[index].width, accuracy: 0.001, "第 \(index) 栏 width 不变")
            XCTAssertEqual(frame.height, beforeFrames[index].height, accuracy: 0.001, "第 \(index) 栏 height 不变")
        }

        let contentView = try XCTUnwrap(fixture.splitView.window?.contentView)
        guard let overlay = hairlines(in: fixture.splitView).first else {
            return XCTFail("应有 1 条 overlay")
        }
        XCTAssertTrue(overlay.superview === contentView, "hairline 的 superview 必须是 window.contentView")
        XCTAssertTrue(contentView.subviews.last === overlay, "overlay 加在 contentView 末尾（最上层，压过玻璃）")
    }

    /// 改坏方式：换算时用 divider.frame（splitView 坐标）直接当 contentView 坐标 → 断言变红。
    func testHairlineFrameMatchesDividerInContentCoordinates() throws {
        let fixture = makeFixture()
        normalize(fixture)

        let contentView = try XCTUnwrap(fixture.splitView.window?.contentView)
        let dividerRect = fixture.splitView.convert(fixture.contentDivider.frame, to: contentView)
        guard let overlay = hairlines(in: fixture.splitView).first else {
            return XCTFail("应有 1 条 overlay")
        }

        XCTAssertTrue(overlay.superview === contentView, "overlay 活在 contentView 坐标里")
        XCTAssertLessThanOrEqual(
            abs(overlay.frame.midX - dividerRect.midX),
            0.5,
            "contentView 坐标下 overlay 中心对齐分隔视图中心"
        )
        XCTAssertEqual(overlay.frame.width, 1, accuracy: 1e-6, "宽度仍是 1pt")
        XCTAssertEqual(overlay.frame.minY, dividerRect.minY, accuracy: 1e-6, "垂直起点对齐")
        XCTAssertEqual(overlay.frame.height, dividerRect.height, accuracy: 1e-6, "高度 = 分隔视图高度")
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
