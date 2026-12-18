//
//  MacSidebarOverlayInset.swift
//  TingFi
//  target: macos-only
//
//  覆盖式侧栏（全屏 / 任意 overlay 态）下的列表穿透修复（2026-12-18）：
//  macOS 26+ 的 NavigationSplitView 在覆盖式侧栏下，内容列 pane 从 x=0 开始铺在
//  侧栏下面（真机日志 panes=[0/210, 0/630, 631/649]；非覆盖态是 [0/210, 210/420, ...]）。
//  玻璃模式为了整窗同一张封面玻璃，侧栏自己的玻璃底板已被 MacSidebarMaterialStripper
//  摘掉 → 下层列表（contentList）就透出来。
//
//  用户已否决「给侧栏补一层玻璃底/面板」（de986be7 → 8d1c5bd9 撤回）。
//  方向改为：内容列在覆盖态下让出侧栏宽度（leading inset），侧栏区域自然露出
//  与别处同一张窗底玻璃。非覆盖态 / 侧栏折叠 / 拖动调宽都按同一几何判据算。
//
//  几何判据是纯函数（MacSidebarOverlayInsetPolicy，单测见 MacSidebarOverlayInsetTests.swift）；
//  探针在窗口坐标里取「侧栏 pane 窗口 frame」与「探针自身窗口 frame」判重叠（`.background`
//  在 `.padding` 外侧，自身 frame 不随 inset 变，无反馈振荡）。⚠️ 禁用 contentPane.frame：
//  macOS 27 恒报旧覆盖态 0/630（实际 210/420），会误算 210 把列表挤成 210 宽（12-18 回归）。
//

import AppKit
import SwiftUI

/// 覆盖式侧栏的内容列 inset 判据（纯几何，单测覆盖）。
enum MacSidebarOverlayInsetPolicy {
    /// 内容列需要让出的 leading inset = max(0, sidebar.maxX - content.minX)。
    ///
    /// - 覆盖态（内容列 pane 从 x=0 起、铺在侧栏下面）→ 侧栏宽度（如 210）
    /// - 非覆盖态（content.minX ≥ sidebar.maxX）→ 0
    /// - 侧栏折叠 / 宽度 0 → 0
    /// - 部分重叠（content.minX 落在侧栏内部）→ 重叠宽度
    /// - 内容列在侧栏右侧、无重叠 → 0
    static func leadingInset(sidebarFrame: CGRect, contentFrame: CGRect) -> CGFloat {
        max(0, sidebarFrame.maxX - contentFrame.minX)
    }
}

/// 探针：挂在内容列的 background（覆盖整列外框），从最近的 enclosing NSSplitView 读
/// 侧栏 pane（arrangedSubviews[0]）的窗口坐标 frame，与探针自身的窗口坐标 frame 判重叠，
/// 算出 inset 后异步回调给 SwiftUI。
///
/// 监听布局变化的路径：
/// - `layout()` / `viewDidMoveToWindow()` / `viewDidMoveToSuperview()`（自身布局与层级变化）
/// - `NSSplitView.didResizeSubviewsNotification`（拖动侧栏调宽、折叠/展开、切全屏）
/// - `NSWindow.didResizeNotification` / 全屏进入退出通知（窗口尺寸变化）
///
/// 只读 frame，不改任何视图属性；命中测试返回 nil，不挡点击/拖拽。
struct MacSidebarOverlayInsetProbe: NSViewRepresentable {
    let onInsetChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onInsetChange = onInsetChange
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onInsetChange = onInsetChange
        nsView.refresh()
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.stopObserving()
    }

    final class ProbeView: NSView {
        var onInsetChange: ((CGFloat) -> Void)?

        private weak var splitView: NSSplitView?
        private weak var observedWindow: NSWindow?
        private var observerTokens: [NSObjectProtocol] = []
        private var lastScheduledInset: CGFloat?
        private var isRefreshing = false

        deinit {
            // deinit 是 nonisolated；NSView 存储属性主线程独占（视图只在主线程拆）。
            MainActor.assumeIsolated {
                observerTokens.forEach(NotificationCenter.default.removeObserver)
                observerTokens.removeAll()
            }
        }

        /// 纯背景探针：不参与命中测试（不挡侧栏/列表的点击与拖拽）。
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                stopObserving()
                return
            }
            refresh()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            refresh()
        }

        override func layout() {
            super.layout()
            refresh()
        }

        /// 读窗口坐标 frame → 算 inset → 同值去重后主线程异步回写。
        func refresh() {
            guard !isRefreshing else { return }
            isRefreshing = true
            defer { isRefreshing = false }

            guard window != nil, let splitView = locateSplitView() else { return }
            syncObservers(for: splitView)
            guard splitView.isVertical else { return }

            let arranged = splitView.arrangedSubviews
            guard arranged.count >= 2 else { return }
            let contentIndex = arranged.firstIndex(where: { isDescendant(of: $0) }) ?? 1
            guard contentIndex > 0, contentIndex < arranged.count else { return }
            let sidebarPane = arranged[0]
            let contentPane = arranged[contentIndex]

            guard !sidebarPane.isHidden, !contentPane.isHidden else {
                scheduleInset(0)
                return
            }
            // 窗口坐标：侧栏从 split view 换算，内容列取探针自身外框（contentPane.frame 是旧几何）。
            let sidebarFrame = splitView.convert(sidebarPane.frame, to: nil)
            let contentFrame = convert(bounds, to: nil)
            guard contentFrame.width > 0, contentFrame.height > 0 else { return }

            let inset = MacSidebarOverlayInsetPolicy.leadingInset(
                sidebarFrame: sidebarFrame,
                contentFrame: contentFrame
            )
            scheduleInset(inset)
        }

        /// 离开窗口 / dismantle：停掉通知观察（幂等）。
        func stopObserving() {
            observerTokens.forEach(NotificationCenter.default.removeObserver)
            observerTokens.removeAll()
            splitView = nil
            observedWindow = nil
        }

        private func syncObservers(for splitView: NSSplitView) {
            if self.splitView === splitView, observedWindow === window, !observerTokens.isEmpty {
                return
            }
            stopObserving()
            self.splitView = splitView
            observedWindow = window

            let center = NotificationCenter.default
            let windowNames: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            let splitName = NSSplitView.didResizeSubviewsNotification
            observerTokens.append(center.addObserver(
                forName: splitName, object: splitView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
            if let window {
                for name in windowNames {
                    observerTokens.append(center.addObserver(
                        forName: name, object: window, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.refresh() }
                    })
                }
            }
        }

        private func scheduleInset(_ inset: CGFloat) {
            guard inset != lastScheduledInset else { return }
            lastScheduledInset = inset
            // 不在布局 / SwiftUI 更新期同步改 state：主队列异步回写；后续值覆盖前值。
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastScheduledInset == inset else { return }
                self.onInsetChange?(inset)
            }
        }

        /// 最近的 enclosing NSSplitView（沿 superview 链，限深防误伤）。
        private func locateSplitView() -> NSSplitView? {
            var node = superview
            var depth = 0
            while let view = node, depth < 20 {
                if let splitView = view as? NSSplitView { return splitView }
                node = view.superview
                depth += 1
            }
            return nil
        }
    }
}
