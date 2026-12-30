//
//  MacTableSidebarClipTests.swift
//  TingFiMacTests
//
//  列表横向滚动恢复（2026-12-24）的两道防护：
//  ① 侧栏裁切几何纯函数 MacTableSidebarClip.maskFrame 单测（覆盖态裁切 / docked 清 mask / 边界钳制）；
//  ② 旧行为回归契约：不再收敛列宽、不再锁横向滚动、三栏内容列保持 320/420/600。
//

import CoreGraphics
import XCTest

final class MacTableSidebarClipTests: XCTestCase {
    // MARK: - ① 侧栏裁切几何

    func testOverlaySidebarCropsLeadingWidth() {
        let frame = MacTableSidebarClip.maskFrame(
            bounds: CGRect(x: 0, y: 0, width: 630, height: 500),
            leadingInset: 210,
            trailingInset: 0
        )
        XCTAssertEqual(frame, CGRect(x: 210, y: 0, width: 420, height: 500), "覆盖态 210：mask 从侧栏右缘开始")
    }

    func testDockedInsetIsNoMask() {
        XCTAssertNil(
            MacTableSidebarClip.maskFrame(
                bounds: CGRect(x: 0, y: 0, width: 420, height: 500),
                leadingInset: 0,
                trailingInset: 0
            ),
            "docked（inset=0）：不挂 mask"
        )
    }

    func testTrailingInsetIsSubtracted() {
        let frame = MacTableSidebarClip.maskFrame(
            bounds: CGRect(x: 0, y: 0, width: 630, height: 480),
            leadingInset: 210,
            trailingInset: 20
        )
        XCTAssertEqual(frame, CGRect(x: 210, y: 0, width: 400, height: 480), "右侧 inset 从 mask 宽里扣掉")
    }

    func testCollapsedOrNegativeLeadingInsetIsNoMask() {
        for inset in [CGFloat(-12), 0.2, 0.5] {
            XCTAssertNil(
                MacTableSidebarClip.maskFrame(
                    bounds: CGRect(x: 0, y: 0, width: 420, height: 500),
                    leadingInset: inset,
                    trailingInset: 0
                ),
                "leadingInset=\(inset) 视为无侧栏覆盖：不挂 mask"
            )
        }
    }

    func testNarrowerThanInsetsClampsWidthToZero() {
        let frame = MacTableSidebarClip.maskFrame(
            bounds: CGRect(x: 0, y: 0, width: 300, height: 400),
            leadingInset: 210,
            trailingInset: 200
        )
        XCTAssertEqual(frame, CGRect(x: 210, y: 0, width: 0, height: 400), "窗口窄于 inset 合计：宽度钳到 0，不为负")
    }

    // MARK: - ② 源码契约（防旧行为回归）

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testResizerUsesSidebarClipAndDropsColumnFit() throws {
        let resizer = try source("TingFi/Mac/MacTrackColumnResizer.swift")
        XCTAssertTrue(resizer.contains("MacTableHorizontalBehavior.applySidebarClip(of:"), "resizer 走侧栏绘制裁剪")
        XCTAssertFalse(resizer.contains("applyFittedColumnWidthsIfNeeded"), "不再把列宽强行收敛回可视宽")
        XCTAssertFalse(resizer.contains("MacTrackColumnFit.fitted("), "不再调用列宽收敛算法")
        XCTAssertFalse(resizer.contains("lockHorizontalScroll"), "不再锁横向滚动")
    }

    func testLocateScrollDoesNotLockHorizontalScrolling() throws {
        let locate = try source("TingFi/Mac/MacTrackListView+LocateScroll.swift")
        XCTAssertFalse(locate.contains("horizontalScrollElasticity"), "不再关横向回弹")
        XCTAssertFalse(locate.contains("setBoundsOrigin"), "不再把横向位置钉回静止位")
        XCTAssertTrue(locate.contains("MacTableHorizontalBehavior"), "横向行为仍归唯一入口")
    }

    /// 网络曲库共享表（SMB/WebDAV）在覆盖式侧栏下同样按侧栏右缘裁剪：
    /// 挂同一观察者 → 复用 applySidebarClip 唯一入口 → 监听全屏/窗口/滚动几何 → 离窗停观察。
    func testRemoteLibraryTableAttachesSidebarClipObserver() throws {
        let remote = try source("TingFi/Views/OnlineLibrary/RemoteLibraryRowViews.swift")
        XCTAssertTrue(remote.contains("MacTableSidebarClipObserver()"), "RemoteLibraryTable 必须挂侧栏裁剪观察者")
        let locate = try source("TingFi/Mac/MacTrackListView+LocateScroll.swift")
        XCTAssertTrue(locate.contains("struct MacTableSidebarClipObserver"), "观察者定义在唯一 AppKit 滚动入口文件")
        XCTAssertTrue(locate.contains("MacTableHorizontalBehavior.applySidebarClip(of: table)"), "观察者复用唯一裁剪入口")
        XCTAssertTrue(locate.contains("NSWindow.didEnterFullScreenNotification"), "监听全屏进入")
        XCTAssertTrue(locate.contains("NSWindow.didExitFullScreenNotification"), "监听全屏退出")
        XCTAssertTrue(locate.contains("NSTableView.columnDidResizeNotification"), "监听列宽变化")
        XCTAssertTrue(locate.contains("viewWillMove(toWindow"), "离窗/销毁前停观察")
        XCTAssertTrue(locate.contains("stopObserving()"), "观察者必须可摘除")
    }

    func testThreeColumnLayoutKeeps320_420_600() throws {
        let layout = try source("TingFi/Mac/MacLibraryView+Layout.swift")
        XCTAssertTrue(
            layout.contains(".navigationSplitViewColumnWidth(min: 320, ideal: 420, max: 600)"),
            "三栏内容列保持 min 320 / ideal 420 / max 600（不再固定 420）"
        )
        XCTAssertFalse(layout.contains("min: 420, ideal: 420"), "不得再固定 min=ideal=420")
    }
}
