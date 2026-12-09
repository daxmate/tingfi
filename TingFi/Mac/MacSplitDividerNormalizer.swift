//
//  MacSplitDividerNormalizer.swift
//  TingFi
//  target: macos-only
//
//  只把内容列右侧那条 AppKit 纯黑分隔线 alpha 置 0（2026-12-08 真机：2x 像素 (0,0,0)）；
//  可见的 1pt 细线由 SwiftUI 画（MacLibraryView+Layout 的 macColumnHairline：暗色白 10% /
//  亮色黑 10%，与表格行分隔线同款）。本文件不碰视图层级、不依赖挂载时机，因此不会再出现
//  「overlay 挂不上 → 线不显示」；alpha=0 只影响绘制，拖动调宽 / 光标形状不受影响。
//  原始 alpha 在分隔视图消失 / 不再命中 / 离窗 / dismantle 时还原。
//

import AppKit
import SwiftUI

/// 判据（纯函数）：只碰内容列右侧（minX ≥ 300，避开侧栏边界）的 ≤ 6pt 细热区
/// （实测内容列分隔视图 5pt，线只占正中 1pt；更宽的是手柄，交给系统）。
enum MacSplitDividerPolicy {
    static let minColumnBoundaryOffset: CGFloat = 300
    static let maxDividerWidth: CGFloat = 6

    static func shouldNormalize(minX: CGFloat, width: CGFloat) -> Bool {
        width > 0 && width <= maxDividerWidth && minX >= minColumnBoundaryOffset
    }
}

/// 接管探针：挂在 `MacLibraryView.splitLayout` 的 `.background(...)`，两种版式共用。
struct MacSplitDividerNormalizer: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) { view.normalize() }
    static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.restore() }

    final class ProbeView: NSView {
        private struct ManagedDivider {
            weak var divider: NSView?
            let originalAlpha: CGFloat
        }
        private var managedDividers: [ManagedDivider] = []
        private var lastLoggedSignature: String?
        private var loggedMissingSplitView = false

        override func layout() { super.layout(); normalize() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { restore(); return } // 离窗 = 视图树拆除（与 dismantle 都幂等）
            needsLayout = true
            normalize()
        }

        func normalize() {
            guard window != nil else { return }
            guard let splitView = locateSplitView() else {
                if !loggedMissingSplitView {
                    loggedMissingSplitView = true
                    AppLog.warn(.ui, "[split-divider] NSSplitView not found under window content — no-op")
                }
                return
            }
            normalize(splitView: splitView)
        }

        /// 命中的分隔视图 alpha=0，其余还原；只写 alpha，不改视图层级（layout 里可安全调用）。
        func normalize(splitView: NSSplitView) {
            guard splitView.isVertical else { return } // 只处理列分隔线
            let arranged = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
            let candidates = splitView.subviews.filter { !arranged.contains(ObjectIdentifier($0)) }
            var live: [ManagedDivider] = []
            var details: [String] = []
            for subview in candidates where MacSplitDividerPolicy.shouldNormalize(
                minX: subview.frame.minX,
                width: subview.frame.width
            ) {
                details.append(Self.describe(subview.frame))
                if let existing = managedDividers.first(where: { $0.divider === subview }) {
                    live.append(existing) // 先记原值再置 0；SwiftUI 重建可能写回 alpha，每次对账重置
                } else {
                    live.append(ManagedDivider(divider: subview, originalAlpha: subview.alphaValue))
                }
                if subview.alphaValue != 0 { subview.alphaValue = 0 }
            }
            for entry in managedDividers where !live.contains(where: { $0.divider === entry.divider }) {
                entry.divider?.alphaValue = entry.originalAlpha
            }
            managedDividers = live
            let panes = splitView.arrangedSubviews.map { Self.describe($0.frame) }
            let signature = "\(type(of: splitView)) subviews=\(splitView.subviews.count) matched=\(live.count)"
                + " panes=[\(panes.joined(separator: ", "))] details=[\(details.joined(separator: ", "))]"
            if signature != lastLoggedSignature {
                lastLoggedSignature = signature
                AppLog.warn(.ui, "[split-divider] \(signature)")
            }
        }

        func restore() {
            managedDividers.forEach { $0.divider?.alphaValue = $0.originalAlpha }
            managedDividers.removeAll()
            lastLoggedSignature = nil
        }

        private func locateSplitView() -> NSSplitView? {
            guard let root = window?.contentView else { return nil }
            return Self.firstSplitView(in: root, depth: 0)
        }

        private static func firstSplitView(in view: NSView, depth: Int) -> NSSplitView? {
            guard depth <= 12 else { return nil } // 工具栏 / 标题栏里不会有主分栏
            for subview in view.subviews {
                if let splitView = subview as? NSSplitView { return splitView }
                if let found = firstSplitView(in: subview, depth: depth + 1) { return found }
            }
            return nil
        }

        private static func describe(_ rect: NSRect) -> String {
            String(format: "%.1f/%.1f", Double(rect.minX), Double(rect.width))
        }
    }
}
