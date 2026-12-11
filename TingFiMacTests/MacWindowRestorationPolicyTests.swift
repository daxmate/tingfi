//
//  MacWindowRestorationPolicyTests.swift
//  TingFiMacTests
//
//  覆盖 MacWindowRestorationPolicy 的口径（纯逻辑）与 MacWindowRestorationApplicator
//  对真实 NSWindow / NSPanel 的落地：只关带标题栏窗口的可恢复性，浮层一个属性都不动。
//

import AppKit
import XCTest

@MainActor
final class MacWindowRestorationPolicyTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
    }

    private func traits(
        isPanel: Bool = false,
        isMainWindow: Bool = false,
        hasTitleBar: Bool = false
    ) -> MacWindowRestorationPolicy.Traits {
        MacWindowRestorationPolicy.Traits(
            isPanel: isPanel,
            isMainWindow: isMainWindow,
            hasTitleBar: hasTitleBar
        )
    }

    // MARK: - 纯策略

    func testTitledWindowDisablesRestoration() {
        XCTAssertTrue(
            MacWindowRestorationPolicy.shouldDisableRestoration(for: traits(hasTitleBar: true)),
            "带标题栏窗口默认可恢复（会拍位图快照），必须关"
        )
    }

    func testTitledMainWindowDisablesRestoration() {
        XCTAssertTrue(
            MacWindowRestorationPolicy.shouldDisableRestoration(
                for: traits(isMainWindow: true, hasTitleBar: true)
            ),
            "主窗是 13MB 快照的主要来源"
        )
    }

    func testTitledPanelDisablesRestoration() {
        XCTAssertTrue(
            MacWindowRestorationPolicy.shouldDisableRestoration(
                for: traits(isPanel: true, hasTitleBar: true)
            ),
            "带标题栏的 NSPanel 默认也可恢复（实测 true），不能因为 isPanel 就放过"
        )
    }

    func testBorderlessPanelKeepsSystemDefault() {
        XCTAssertFalse(
            MacWindowRestorationPolicy.shouldDisableRestoration(for: traits(isPanel: true)),
            "迷你 / 歌词 / 桌面浮窗默认就不可恢复，不写任何属性"
        )
    }

    func testBorderlessWindowKeepsSystemDefault() {
        XCTAssertFalse(
            MacWindowRestorationPolicy.shouldDisableRestoration(for: traits()),
            "无边框非面板窗口保持 AppKit 默认"
        )
    }

    func testBorderlessMainWindowDisablesRestoration() {
        XCTAssertTrue(
            MacWindowRestorationPolicy.shouldDisableRestoration(for: traits(isMainWindow: true)),
            "主窗即使改成无边框也要关（防御整窗玻璃改 styleMask）"
        )
    }

    // MARK: - 真实窗口落地

    func testApplicatorDisablesTitledWindowAndIsIdempotent() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        MacTestSupport.hideFromScreen(window)
        XCTAssertTrue(window.isRestorable, "前提：带标题栏窗口默认可恢复")

        let first = MacWindowRestorationApplicator.apply(to: window, isMainWindow: true)
        XCTAssertTrue(first, "首次应用应当真的改动窗口")
        XCTAssertFalse(window.isRestorable, "应用后必须不再参与状态恢复")
        XCTAssertNil(window.restorationClass)

        let second = MacWindowRestorationApplicator.apply(to: window, isMainWindow: true)
        XCTAssertFalse(second, "重复应用必须是 no-op（became-key 会反复触发）")
        XCTAssertFalse(window.isRestorable)
    }

    func testApplicatorLeavesBorderlessPanelUntouched() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        MacTestSupport.hideFromScreen(panel)
        XCTAssertFalse(panel.isRestorable, "前提：无边框面板默认不可恢复")

        let changed = MacWindowRestorationApplicator.apply(to: panel, isMainWindow: false)
        XCTAssertFalse(changed, "浮层不该被写任何属性")
        XCTAssertFalse(panel.isRestorable)
    }
}
