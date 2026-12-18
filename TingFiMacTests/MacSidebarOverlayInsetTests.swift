//
//  MacSidebarOverlayInsetTests.swift
//  TingFiMacTests
//
//  覆盖式侧栏内容列 inset 的纯几何判据（2026-12-18）：
//  生产实现 TingFi/Mac/MacSidebarOverlayInset.swift（不复制逻辑）。
//  覆盖：覆盖态 210 / 非覆盖 0 / 侧栏折叠 0 / 部分重叠 30 / 负重叠 0。
//

import CoreGraphics
import XCTest

final class MacSidebarOverlayInsetTests: XCTestCase {
    private let sidebar = CGRect(x: 0, y: 0, width: 210, height: 800)

    /// 覆盖态（真机日志 panes=[0/210, 0/630, 631/649]）：内容列 pane 从 x=0 起 → 让出 210。
    /// 改坏方式：改成 min(sidebar.maxX, ...) 或返回 0 → 断言变红。
    func testOverlaySidebarReturnsSidebarWidth() {
        let content = CGRect(x: 0, y: 0, width: 630, height: 800)
        XCTAssertEqual(
            MacSidebarOverlayInsetPolicy.leadingInset(sidebarFrame: sidebar, contentFrame: content),
            210,
            accuracy: 1e-9
        )
    }

    /// 非覆盖态（panes=[0/210, 210/420, ...]）：内容列紧接侧栏右侧 → 0。
    func testNonOverlayReturnsZero() {
        let content = CGRect(x: 210, y: 0, width: 420, height: 800)
        XCTAssertEqual(
            MacSidebarOverlayInsetPolicy.leadingInset(sidebarFrame: sidebar, contentFrame: content),
            0,
            accuracy: 1e-9
        )
    }

    /// 侧栏折叠 / 宽度 0：sidebar.maxX = 0 → 0。
    func testCollapsedSidebarReturnsZero() {
        let collapsed = CGRect(x: 0, y: 0, width: 0, height: 800)
        let content = CGRect(x: 0, y: 0, width: 630, height: 800)
        XCTAssertEqual(
            MacSidebarOverlayInsetPolicy.leadingInset(sidebarFrame: collapsed, contentFrame: content),
            0,
            accuracy: 1e-9
        )
    }

    /// 部分重叠：内容列起点落在侧栏内部（x=180，侧栏右缘 210）→ 重叠宽度 30。
    func testPartialOverlapReturnsOverlapWidth() {
        let content = CGRect(x: 180, y: 0, width: 600, height: 800)
        XCTAssertEqual(
            MacSidebarOverlayInsetPolicy.leadingInset(sidebarFrame: sidebar, contentFrame: content),
            30,
            accuracy: 1e-9
        )
    }

    /// 负重叠（内容列在侧栏右侧之外，x=300 > 210）→ 钳制为 0，不出现负 padding。
    func testNegativeOverlapClampsToZero() {
        let content = CGRect(x: 300, y: 0, width: 400, height: 800)
        XCTAssertEqual(
            MacSidebarOverlayInsetPolicy.leadingInset(sidebarFrame: sidebar, contentFrame: content),
            0,
            accuracy: 1e-9
        )
    }
}
