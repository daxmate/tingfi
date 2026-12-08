//
//  MacSplitDividerNormalizer.swift
//  TingFi
//  target: macos-only
//
//  主窗 NavigationSplitView 的列分隔线在整窗玻璃上被 AppKit 画成一条 **纯黑 1pt 竖线**
//  （2026-12-08 用户截图反馈；2x 截图逐像素为 (0,0,0)、贯穿内容区全高、位置正是列分隔线）。
//  本文件只改「分隔线画成什么」，不动分栏结构 / 栏宽 / 拖动能力：
//
//    - 探针（NSViewRepresentable）在窗口内容视图里定位 NSSplitView；
//    - 只处理 **非 arrangedSubviews** 的子视图（AppKit 的分隔视图就在这一层；
//      arrangedSubviews 是列内容，绝不能碰）；
//    - 给每个符合判据的分隔视图，在**它自己那条 1pt 细线的位置**铺一个「系统分隔线色」
//      的覆盖子视图（不铺满整个热区，见下方实测）；覆盖视图 hitTest 返回 nil，
//      鼠标事件（拖动分隔线 / 鼠标形状）原样落到分隔视图 / NSSplitView 本身。
//
//  实测（2026-12-08，macOS 27，离屏夹具：NavigationSplitView 三栏 1400×900）：
//    · NSSplitView subviews=8 / arrangedSubviews=3；分隔视图是 NSSplitDividerView（不在 arranged）
//    · 内容列↔右栏分隔视图 frame = (628, 0, **5**, 900)：5pt 是拖动热区，**不是**线宽
//    · 线在热区正中 1pt（628+2 → 630…631），暗色下离屏渲染为白色 12%（31,31,31,31）
//    · 侧栏边界另有 0.5pt 分隔线 + _NSSplitViewShadowView，minX≈210，按判据跳过
//  所以判据里的宽度上限是「热区宽度 ≤ 6pt」，覆盖层只盖中间 1pt —— 铺满 5pt 会变成 5pt 亮带。
//
//  ⚠️ 为什么用覆盖层而不是改 splitView.dividerStyle：dividerStyle 只管粗细/样式，
//  绘制颜色仍由分隔视图自己决定（用户截图逐像素为纯黑）；而直接给分隔视图换 wantsLayer
//  背景会连它自己的交互层一起换掉。覆盖层是「只加绘制、不加交互」的最小手术。
//  ⚠️ 判据（`MacSplitDividerPolicy`）：只碰内容列右侧的分隔线（minX ≥ 300，避开侧栏边界），
//  且只碰 1–2pt 的细线。侧栏边界的线是设计的一部分，不归本文件管。
//  ⚠️ 找不到 NSSplitView / 分隔视图时只记一条 AppLog 就 no-op，不崩溃、不猜结构；
//  dismantle 时移除全部覆盖视图并还原。
//

import AppKit
import SwiftUI

/// 哪一条 NSSplitView 分隔线该被换成系统分隔线观感（纯函数，判据唯一入口）。
enum MacSplitDividerPolicy {
    /// 侧栏边界以内不碰：侧栏 max 280，300 以内不可能是内容列分隔线。
    static let minColumnBoundaryOffset: CGFloat = 300
    /// 分隔视图宽度上限：实测内容列分隔视图 5pt（拖动热区，线只占中间 1pt）。
    /// 更宽的是手柄 / 折叠交互区（实测 12–15pt），交给系统。
    static let maxDividerWidth: CGFloat = 6
    /// 真正画出来那条线的宽度：系统在热区里居中画 1pt。
    static let hairlineWidth: CGFloat = 1

    /// - Parameters:
    ///   - minX: 分隔视图在 NSSplitView 坐标系里的左边界（列分隔线 = 竖直线的 x）。
    ///   - width: 分隔视图宽度（拖动热区，不一定是线宽）。
    static func shouldNormalize(minX: CGFloat, width: CGFloat) -> Bool {
        width > 0 && width <= maxDividerWidth && minX >= minColumnBoundaryOffset
    }

    /// 覆盖层该铺的矩形：热区正中、1pt 宽、全高（与系统画线的位置一致）。
    static func hairlineFrame(in bounds: CGRect) -> CGRect {
        CGRect(
            x: (bounds.width - hairlineWidth) / 2,
            y: bounds.minY,
            width: hairlineWidth,
            height: bounds.height
        )
    }
}

/// 主窗列分隔线的颜色归一化探针（TingFiMac only）。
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

    /// 探针视图：定位窗口里的 NSSplitView，给内容列右侧的分隔视图铺「系统分隔线色」覆盖层。
    final class ProbeView: NSView {
        /// 覆盖层与它铺住的分隔视图（弱引用：视图树重建即失效）
        private struct DividerOverlay {
            weak var divider: NSView?
            weak var overlay: NSView?
        }

        private var overlays: [DividerOverlay] = []
        /// 日志节流：同一判定结果只记一条（layout 每帧都会调 normalize）
        private var loggedMissingSplitView = false
        private var loggedSplitViewSummary = false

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
                    AppLog.info(.ui, "[split-divider] NSSplitView not found under window content — no-op")
                }
                return
            }
            // 只处理竖直分栏（列分隔线）；水平分隔线的 minX 判据本来也不会命中
            guard splitView.isVertical else { return }

            let arranged = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
            var liveOverlays: [DividerOverlay] = []
            var normalizedCount = 0

            for subview in splitView.subviews {
                // arrangedSubviews = 列内容，绝不碰；剩下的才是 AppKit 的分隔视图
                guard !arranged.contains(ObjectIdentifier(subview)) else { continue }
                guard MacSplitDividerPolicy.shouldNormalize(
                    minX: subview.frame.minX,
                    width: subview.frame.width
                ) else { continue }
                normalizedCount += 1

                if let existing = overlays.first(where: { $0.divider === subview }),
                   let overlay = existing.overlay,
                   overlay.superview === subview {
                    overlay.frame = MacSplitDividerPolicy.hairlineFrame(in: subview.bounds)
                    liveOverlays.append(existing)
                } else {
                    let overlay = installOverlay(on: subview)
                    liveOverlays.append(DividerOverlay(divider: subview, overlay: overlay))
                }
            }

            // 回收：分隔视图消失 / 不再符合判据 / 被别处覆盖的条目
            for entry in overlays where !liveOverlays.contains(where: { $0.divider === entry.divider }) {
                entry.overlay?.removeFromSuperview()
            }
            overlays = liveOverlays

            if !loggedSplitViewSummary {
                loggedSplitViewSummary = true
                let summary = "[split-divider] NSSplitView=\(type(of: splitView)) " +
                    "subviews=\(splitView.subviews.count) normalized=\(normalizedCount)"
                AppLog.info(.ui, summary)
            }
        }

        /// 移除全部覆盖视图（离开视图树时还原到改动前）。
        func restore() {
            for entry in overlays {
                entry.overlay?.removeFromSuperview()
            }
            overlays.removeAll()
        }

        // MARK: - 定位 / 安装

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

        private func installOverlay(on divider: NSView) -> NSView {
            let overlay = SeparatorFillView(frame: MacSplitDividerPolicy.hairlineFrame(in: divider.bounds))
            // 宽度固定 1pt、居中：左右边距一起伸缩，只有高度跟热区走
            overlay.autoresizingMask = [.minXMargin, .maxXMargin, .height]
            divider.addSubview(overlay, positioned: .above, relativeTo: nil)
            return overlay
        }
    }
}

/// 覆盖在分隔视图上的纯绘制层：填 `NSColor.separatorColor`，不参与命中测试。
private final class SeparatorFillView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSBezierPath(rect: bounds).fill()
    }

    /// 拖动分隔线 / 鼠标形状都必须落到下面的分隔视图本身。
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// 亮/暗切换要重画（separatorColor 是动态色）。
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
