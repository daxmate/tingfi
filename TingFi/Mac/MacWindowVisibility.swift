//
//  MacWindowVisibility.swift
//  TingFi
//  TingFiMac target only.
//
//  窗口「实际可见」判定 + 只读探针（2026-12-07 频谱可见性门控）。
//
//  为什么需要：窗口最小化 / 被不透明窗口完全遮挡 / orderOut 时，SwiftUI 的
//  onDisappear **不会**触发 ⇒ 播放页频谱继续按 15fps 重绘整窗。实测（macOS，播放中）
//  「Owned physical footprint (unmapped) (graphics)」85–89MB 在最小化后仍然挂着，
//  切走播放页才消失。
//
//  本文件只做两件事：把可见性抽成纯函数（可单测，不碰真实 NSWindow），
//  以及一个不画东西、不参与命中测试的探针把窗口变化回报给调用方。
//

import AppKit
import SwiftUI

/// 窗口可见性纯判定（不依赖真实窗口，便于单测）。
enum MacWindowVisibilityRule {
    /// 可见 == 有窗口 AND 窗口 isVisible AND 未最小化 AND 遮挡状态含 `.visible`。
    ///
    /// 只判 `isVisible` 不够：最小化后 `isVisible` 仍为 true；被其他 App 的不透明
    /// 窗口完全遮住时 `occlusionState` 不含 `.visible`。这两种状态都必须停画。
    static func isVisible(
        hasWindow: Bool,
        isVisible: Bool,
        isMiniaturized: Bool,
        occlusionVisible: Bool
    ) -> Bool {
        hasWindow && isVisible && !isMiniaturized && occlusionVisible
    }

    /// 真实窗口 → 上述纯判定（`nil` 窗口 = 不可见）。
    @MainActor
    static func isVisible(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return isVisible(
            hasWindow: true,
            isVisible: window.isVisible,
            isMiniaturized: window.isMiniaturized,
            occlusionVisible: window.occlusionState.contains(.visible)
        )
    }
}

/// 窗口可见性探针：以 `.background` 附在任意视图上，回报所在窗口的可见性变化。
///
/// - 只读：不改窗口、不做布局、`hitTest` 返回 nil（不挡点击）。
/// - 视图换窗口（被移动到另一个窗口 / 内容树重建）时先反注册旧窗口再注册新窗口。
/// - `dismantleNSView` 反注册，避免观察者泄漏。
/// - 只在可见性真的变化时回报；注册到窗口的那一刻也会回报一次当前值。
/// - ⚠️ 回调发生在 SwiftUI 更新周期内，回调里只改普通引用类型状态，
///   不要直接写 `@State`（会触发「Modifying state during view update」）。
struct MacWindowVisibilityProbe: NSViewRepresentable {
    /// 可见性变化回调（主线程隔离：调用方多为 MainActor 状态）。
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onChange = onChange
        view.sync()
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.detach()
    }

    final class Probe: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        /// 当前注册通知的窗口（弱引用：窗口销毁不阻止 dealloc）。
        private weak var observedWindow: NSWindow?
        private var observerTokens: [NSObjectProtocol] = []
        private var lastReported: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sync()
        }

        /// 跟随窗口变化重新注册；可见性变化时才回报。
        func sync() {
            if observedWindow !== window {
                detach()
                attach(to: window)
            }
            report()
        }

        /// 反注册（窗口切换 / 视图拆除）；幂等。
        func detach() {
            guard !observerTokens.isEmpty else {
                observedWindow = nil
                lastReported = nil
                return
            }
            let center = NotificationCenter.default
            for token in observerTokens {
                center.removeObserver(token)
            }
            observerTokens.removeAll()
            observedWindow = nil
            lastReported = nil
        }

        private func attach(to window: NSWindow?) {
            guard let window else { return }
            observedWindow = window
            let center = NotificationCenter.default
            // 窗口级：最小化 / 恢复 + 遮挡状态（orderOut / orderOnScreen / 被完全遮挡都会
            // 让 occlusionState 丢掉 .visible，AppKit 没有独立的 orderOn/orderOff 通知）。
            let windowNames: [Notification.Name] = [
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.didChangeOcclusionStateNotification,
            ]
            observerTokens = windowNames.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
            }
            // App 级：⌘H 隐藏 / 显示整 App（窗口对象属性不一定变，但确实离开屏幕）。
            let appNames: [Notification.Name] = [
                NSApplication.didHideNotification,
                NSApplication.didUnhideNotification,
            ]
            observerTokens += appNames.map { name in
                center.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
            }
            lastReported = nil
        }

        private func report() {
            let visible = MacWindowVisibilityRule.isVisible(window)
            guard visible != lastReported else { return }
            lastReported = visible
            onChange?(visible)
        }
    }
}
