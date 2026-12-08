//
//  MacSplitDividerNormalizer.swift
//  TingFi
//  target: macos-only
//
//  主窗 NavigationSplitView 的列分隔线在整窗玻璃上被 AppKit 画成一条 **纯黑 1pt 竖线**
//  （2026-12-08 用户截图反馈；2x 截图逐像素为 (0,0,0)、贯穿内容区全高、位置正是列分隔线）。
//
//  上一版用「系统分隔线色覆盖层」只是把纯黑换成深灰 (33,33,33)，用户要的是这条线**消失**；
//  本版改为让命中的分隔视图 **alphaValue = 0**：不绘制，但 NSView 命中测试不看 alpha
//  → 拖动调宽 / 鼠标形状保持不变。命中的视图记下原始 alphaValue，不再命中 / dismantle 时还原。
//
//  实测（2026-12-08，macOS 27，离屏夹具：NavigationSplitView 三栏 1400×900）：
//    · NSSplitView subviews=8 / arrangedSubviews=3；分隔视图是 NSSplitDividerView（不在 arranged）
//    · 内容列↔右栏分隔视图 frame = (628, 0, **5**, 900)：5pt 是拖动热区，**不是**线宽
//    · 线在热区正中 1pt（628+2 → 630…631），暗色下离屏渲染为白色 12%（31,31,31,31）
//    · 侧栏边界另有 0.5pt 分隔线 + _NSSplitViewShadowView，minX≈210，按判据跳过
//  所以判据里的宽度上限是「热区宽度 ≤ 6pt」；alpha=0 作用于整个热区，热区本身不绘制任何像素。
//
//  ⚠️ 判据（`MacSplitDividerPolicy`）：只碰内容列右侧的分隔线（minX ≥ 300，避开侧栏边界），
//  且只碰 ≤ 6pt 的细热区。侧栏边界的线是设计的一部分，不归本文件管。
//  ⚠️ 找不到 NSSplitView 时只记一条 AppLog.warn 就 no-op，不崩溃、不猜结构。
//  ⚠️ 日志只在「命中集合变化」时记一条，带 minX/width 明细，便于用户复现时定位。
//

import AppKit
import SwiftUI

/// 哪一条 NSSplitView 分隔线该被隐藏（纯函数，判据唯一入口）。
enum MacSplitDividerPolicy {
    /// 侧栏边界以内不碰：侧栏 max 280，300 以内不可能是内容列分隔线。
    static let minColumnBoundaryOffset: CGFloat = 300
    /// 分隔视图宽度上限：实测内容列分隔视图 5pt（拖动热区，线只占中间 1pt）。
    /// 更宽的是手柄 / 折叠交互区（实测 12–15pt），交给系统。
    static let maxDividerWidth: CGFloat = 6

    /// - Parameters:
    ///   - minX: 分隔视图在 NSSplitView 坐标系里的左边界（列分隔线 = 竖直线的 x）。
    ///   - width: 分隔视图宽度（拖动热区，不一定是线宽）。
    static func shouldNormalize(minX: CGFloat, width: CGFloat) -> Bool {
        width > 0 && width <= maxDividerWidth && minX >= minColumnBoundaryOffset
    }
}

/// 主窗列分隔线的隐藏探针（TingFiMac only）。
///
/// 挂法：`MacLibraryView.splitLayout` 的 `.background(...)` —— 两种版式（三栏 / 底部条）
/// 共用同一条修饰器链，与 `MacSidebarMaterialStripper` 同一层思路。
struct MacSplitDividerNormalizer: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView {
        ProbeView()
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.normalize()
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.restore()
    }

    /// 探针视图：定位窗口里的 NSSplitView，把内容列右侧的分隔视图 alphaValue 置 0。
    final class ProbeView: NSView {
        /// 被隐藏的分隔视图 + 它的原始 alphaValue（弱引用：视图树重建即失效）
        private struct HiddenDivider {
            weak var divider: NSView?
            let originalAlpha: CGFloat
        }

        private var hiddenDividers: [HiddenDivider] = []
        /// 日志节流：只在命中集合变化时记一条（layout 每帧都会调 normalize）
        private var lastLoggedSignature: String?
        private var loggedMissingSplitView = false

        override func layout() {
            super.layout()
            normalize()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // 换窗口 / 首次入窗后才找得到 NSSplitView；下一次 layout 会重跑
            needsLayout = true
            normalize()
        }

        /// 幂等：每次 layout 都对账一遍（列显示切换会重建分隔视图）。
        func normalize() {
            guard window != nil else { return }
            guard let splitView = locateSplitView() else {
                if !loggedMissingSplitView {
                    loggedMissingSplitView = true
                    AppLog.warn(.ui, "[split-divider] NSSplitView not found under window content — no-op")
                }
                return
            }
            // 只处理竖直分栏（列分隔线）；水平分隔线的 minX 判据本来也不会命中
            guard splitView.isVertical else { return }

            let arranged = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
            var liveDividers: [HiddenDivider] = []
            var details: [String] = []

            for subview in splitView.subviews {
                // arrangedSubviews = 列内容，绝不碰；剩下的才是 AppKit 的分隔视图
                guard !arranged.contains(ObjectIdentifier(subview)) else { continue }
                guard MacSplitDividerPolicy.shouldNormalize(
                    minX: subview.frame.minX,
                    width: subview.frame.width
                ) else { continue }

                details.append("minX=\(Self.format(subview.frame.minX))/width=\(Self.format(subview.frame.width))")

                if let existing = hiddenDividers.first(where: { $0.divider === subview }) {
                    // SwiftUI 重建时可能把 alpha 写回，每次对账都重新置 0
                    if subview.alphaValue != 0 { subview.alphaValue = 0 }
                    liveDividers.append(existing)
                } else {
                    let originalAlpha = subview.alphaValue
                    subview.alphaValue = 0
                    liveDividers.append(HiddenDivider(divider: subview, originalAlpha: originalAlpha))
                }
            }

            // 回收：分隔视图消失 / 不再符合判据 / 被别处覆盖的条目 → 还原原始 alpha
            for entry in hiddenDividers where !liveDividers.contains(where: { $0.divider === entry.divider }) {
                entry.divider?.alphaValue = entry.originalAlpha
            }
            hiddenDividers = liveDividers

            let signature = "NSSplitView=\(type(of: splitView)) " +
                "subviews=\(splitView.subviews.count) matched=\(liveDividers.count) " +
                "details=[\(details.joined(separator: ", "))]"
            if signature != lastLoggedSignature {
                lastLoggedSignature = signature
                AppLog.warn(.ui, "[split-divider] \(signature)")
            }
        }

        /// 离开视图树时还原全部被隐藏的分隔视图。
        func restore() {
            for entry in hiddenDividers {
                entry.divider?.alphaValue = entry.originalAlpha
            }
            hiddenDividers.removeAll()
            lastLoggedSignature = nil
        }

        // MARK: - 定位

        /// 先沿 superview 链找；不在链上（`.background` 是 split view 的兄弟层）时再搜窗口子树。
        private func locateSplitView() -> NSSplitView? {
            var candidate: NSView? = self
            while let view = candidate {
                if let splitView = view as? NSSplitView { return splitView }
                candidate = view.superview
            }
            guard let root = window?.contentView else { return nil }
            return Self.firstSplitView(in: root, depth: 0)
        }

        private static func firstSplitView(in view: NSView, depth: Int) -> NSSplitView? {
            // 深度上限：点检层（工具栏 / 标题栏）里不会再有主分栏，避免整棵树深搜
            guard depth <= 12 else { return nil }
            for subview in view.subviews {
                if let splitView = subview as? NSSplitView { return splitView }
                if let found = firstSplitView(in: subview, depth: depth + 1) { return found }
            }
            return nil
        }

        /// 日志里只保留 1 位小数（frame 可能有半像素）
        private static func format(_ value: CGFloat) -> String {
            String(format: "%.1f", Double(value))
        }
    }
}
