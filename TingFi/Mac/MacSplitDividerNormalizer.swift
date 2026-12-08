//
//  MacSplitDividerNormalizer.swift
//  TingFi
//  target: macos-only
//
//  主窗 NavigationSplitView 的列分隔线在整窗玻璃上被 AppKit 画成一条 **纯黑 1pt 竖线**
//  （2026-12-08 用户截图反馈；2x 逐像素为 (0,0,0)、贯穿内容区全高、位置正是列分隔线）。
//
//  策略（2026-12-08 第三版）=「拦住 AppKit 黑线 + 自绘表线同款细线」：
//    1) 命中的分隔视图 alphaValue = 0：AppKit 的纯黑线不再绘制（命中测试不看 alpha
//       → 拖动调宽 / 鼠标形状不受影响），原始 alpha 记下来，不再命中 / dismantle 时还原。
//    2) 在同一 NSSplitView 里加一条自绘 overlay：宽 **1pt**、高度 = 分隔视图高度、
//       水平居中于热区中心（divider.frame.midX）、按 backingScaleFactor 像素对齐
//       （2x 下正好 2px、不糊边）；颜色 = **暗色外观白 10% / 亮色外观黑 10%** ——
//       与曲目表行分隔线同色同粗。overlay 的 hitTest 恒为 nil，绝不抢鼠标。
//
//  实测依据（2026-12-08，用户 2988×2046 @2x 截图逐像素采样）：
//    · 曲目表行分隔线：厚 2px = **1pt**；颜色 = 背景 + 白 10%
//      （反解 bg (81,114,140) → 线 (98,128,151)、bg (74,112,144) → 线 (92,126,155)，
//       按 线 = bg×(1-a) + 255×a 得 a = 0.096–0.099，三通道一致）
//    · 内容列↔右栏分隔视图 frame = (628, 0, 5, 900)：5pt 是拖动热区，线只占热区正中 1pt
//    · NSSplitView subviews=8 / arrangedSubviews=3；分隔视图是 NSSplitDividerView（不在 arranged）
//    · 侧栏边界另有 0.5pt 分隔线 + _NSSplitViewShadowView，minX≈210，按判据跳过
//  所以判据里的宽度上限是「热区宽度 ≤ 6pt」；alpha=0 作用于整个热区，热区本身不绘制任何像素。
//
//  ⚠️ 判据（`MacSplitDividerPolicy`）：只碰内容列右侧的分隔线（minX ≥ 300，避开侧栏边界），
//  且只碰 ≤ 6pt 的细热区。侧栏边界的线是设计的一部分，不归本文件管。
//  ⚠️ overlay 同一分隔视图只允许 1 个：重复 normalize 不叠加；分隔视图消失、不再命中判据
//  或 restore() 时移除 overlay 并还原原 alpha。
//  ⚠️ 跟帧：overlay 位置由分隔视图的 frameDidChange 通知驱动（拖动调宽 / 窗口缩放每帧变），
//  不依赖 ProbeView.layout() —— probe 在 `.background` 兄弟层，自身 bounds 不变、收不到 layout。
//  观察者在 restore / 回收条目 / 离开窗口（viewDidMoveToWindow 为 nil）时摘除，
//  并把 postsFrameChangedNotifications 还原。
//  ⚠️ 找不到 NSSplitView 时只记一条 AppLog.warn 就 no-op，不崩溃、不猜结构。
//  ⚠️ 日志只在「命中集合变化」时记一条，带 minX/width 与 overlay 的 x/width/scale。
//

import AppKit
import SwiftUI

/// 哪一条 NSSplitView 分隔线该被接管（纯函数，判据唯一入口）。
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

/// 表线同款的 1pt 细线：只负责绘制，绝不参与命中测试。
///
/// 规格来自实测（2026-12-08 用户截图）：行分隔线 = 1pt、白 10%（暗色玻璃下），
/// 亮色外观对称取黑 10%（深色线在浅色背景上才是同一种「比背景深 10%」的观感）。
@MainActor
final class MacSplitDividerHairlineView: NSView {
    /// 线宽（pt）：与表格行分隔线一致（实测 2px @2x）。
    static let thickness: CGFloat = 1
    /// 线的不透明度：实测反解 0.096–0.099 → 取 0.10。
    static let opacity: CGFloat = 0.10

    /// 动态色：暗色外观白 10%，亮色外观黑 10%。
    static let tintColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: NSColor = isDark ? .white : .black
        return base.withAlphaComponent(MacSplitDividerHairlineView.opacity)
    }

    /// 把动态色按指定外观解析成具体 RGB（CALayer 不会自己解析动态色）。
    static func resolvedColor(for appearance: NSAppearance) -> NSColor {
        var resolved = NSColor.white
        appearance.performAsCurrentDrawingAppearance {
            resolved = tintColor.usingColorSpace(.sRGB) ?? tintColor
        }
        return resolved
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = []
        applyHairlineColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 不抢鼠标：拖动调宽 / 光标形状完全交给下面的分隔视图。
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyHairlineColor()
    }

    /// 写入 layer 背景色；`appearance` 传 nil 用当前有效外观（测试可显式指定）。
    func applyHairlineColor(for appearance: NSAppearance? = nil) {
        let resolved = Self.resolvedColor(for: appearance ?? effectiveAppearance)
        layer?.backgroundColor = resolved.cgColor
    }
}

/// 主窗列分隔线的接管探针（TingFiMac only）。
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

    /// 探针视图：定位窗口里的 NSSplitView，拦住内容列分隔视图的纯黑线，并铺一条表线同款细线。
    final class ProbeView: NSView {
        /// 被接管的分隔视图 + 它的原始 alphaValue + 配套的 1pt overlay（视图树重建即失效）
        @MainActor
        private final class ManagedDivider {
            weak var divider: NSView?
            let overlay: MacSplitDividerHairlineView
            let originalAlpha: CGFloat
            /// 分隔视图原本是否发 frameDidChange 通知（收工时还原）
            var originalPostsFrameChanged = false
            /// 跟帧观察者：拖动分隔条时分隔视图 bounds/位置每帧变，但 probe 自身不动
            /// → 不能指望 ProbeView.layout()，必须由分隔视图的 frame 通知驱动 overlay 重定位。
            var frameObserver: NSObjectProtocol?

            init(divider: NSView, originalAlpha: CGFloat, overlay: MacSplitDividerHairlineView) {
                self.divider = divider
                self.overlay = overlay
                self.originalAlpha = originalAlpha
            }
        }

        private var managedDividers: [ManagedDivider] = []
        /// 测试 seam：仍挂着的跟帧观察者数量（restore / 回收条目后必须归零，防泄漏）。
        private(set) var activeFrameObserverCount = 0
        /// 日志节流：只在命中集合变化时记一条（layout 每帧都会调 normalize）
        private var lastLoggedSignature: String?
        private var loggedMissingSplitView = false

        override func layout() {
            super.layout()
            normalize()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
                // 离开窗口 = 视图树拆除：摘跟帧观察者、还原 alpha、移除 overlay。
                // 与 dismantleNSView 的 restore() 是两条路径，都幂等。
                restore()
                return
            }
            // 换窗口 / 首次入窗后才找得到 NSSplitView；下一次 layout 会重跑
            needsLayout = true
            normalize()
        }

        /// 幂等：先定位 NSSplitView，再对账（列显示切换会重建分隔视图）。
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

        /// 对账一个 NSSplitView：命中判据的分隔视图 alpha=0 + 定位/新建 1pt overlay；
        /// 其余条目还原 alpha 并移除 overlay。`scale` 仅供测试注入（nil = 窗口 backingScaleFactor）。
        func normalize(splitView: NSSplitView, scale explicitScale: CGFloat? = nil) {
            // 只处理竖直分栏（列分隔线）；水平分隔线的 minX 判据本来也不会命中
            guard splitView.isVertical else { return }

            let scale = explicitScale
                ?? splitView.window?.backingScaleFactor
                ?? window?.backingScaleFactor
                ?? 2

            let arranged = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
            var live: [ManagedDivider] = []
            var details: [String] = []
            var overlayDetails: [String] = []

            for subview in splitView.subviews {
                // 自己的 overlay 也是非 arranged 的 1pt 子视图，先排除，绝不当成分隔视图
                guard !(subview is MacSplitDividerHairlineView) else { continue }
                // arrangedSubviews = 列内容，绝不碰；剩下的才是 AppKit 的分隔视图
                guard !arranged.contains(ObjectIdentifier(subview)) else { continue }
                guard MacSplitDividerPolicy.shouldNormalize(
                    minX: subview.frame.minX,
                    width: subview.frame.width
                ) else { continue }

                details.append("minX=\(Self.format(subview.frame.minX))/width=\(Self.format(subview.frame.width))")

                // 先记原值再置 0（SwiftUI 重建时可能把 alpha 写回，每次对账都重新置 0）
                let previousAlpha = subview.alphaValue
                if previousAlpha != 0 { subview.alphaValue = 0 }

                let entry: ManagedDivider
                if let existing = managedDividers.first(where: { $0.divider === subview }) {
                    entry = existing
                } else {
                    entry = ManagedDivider(
                        divider: subview,
                        originalAlpha: previousAlpha,
                        overlay: MacSplitDividerHairlineView(frame: .zero)
                    )
                    observeFrameChanges(of: subview, entry: entry)
                }

                let overlayFrame = position(entry.overlay, for: subview, in: splitView, scale: scale)
                overlayDetails.append(
                    "overlay.x=\(Self.format(overlayFrame.minX))" +
                        "/width=\(Self.format(overlayFrame.width))/scale=\(Self.format(scale))"
                )
                live.append(entry)
            }

            // 回收：分隔视图消失 / 不再符合判据 / 被别处覆盖 → 摘观察者、还原 alpha、移除 overlay
            for entry in managedDividers where !live.contains(where: { $0 === entry }) {
                stopObservingFrameChanges(entry)
                entry.divider?.alphaValue = entry.originalAlpha
                entry.overlay.removeFromSuperview()
            }
            managedDividers = live

            let signature = "NSSplitView=\(type(of: splitView)) " +
                "subviews=\(splitView.subviews.count) matched=\(live.count) " +
                "details=[\(details.joined(separator: ", "))] " +
                "overlays=[\(overlayDetails.joined(separator: ", "))]"
            if signature != lastLoggedSignature {
                lastLoggedSignature = signature
                AppLog.warn(.ui, "[split-divider] \(signature)")
            }
        }

        /// 离开视图树时还原全部分隔视图并移除 overlay（同时摘掉跟帧观察者）。
        func restore() {
            for entry in managedDividers {
                stopObservingFrameChanges(entry)
                entry.divider?.alphaValue = entry.originalAlpha
                entry.overlay.removeFromSuperview()
            }
            managedDividers.removeAll()
            lastLoggedSignature = nil
        }

        // MARK: - 跟帧

        /// 分隔视图 frame 每帧都在变（拖动调宽 / 窗口缩放），而 probe 自身 bounds 不变、
        /// 收不到 layout → overlay 必须由分隔视图的 frameDidChange 通知驱动重定位。
        private func observeFrameChanges(of divider: NSView, entry: ManagedDivider) {
            entry.originalPostsFrameChanged = divider.postsFrameChangedNotifications
            divider.postsFrameChangedNotifications = true
            let token = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: divider,
                queue: .main
            ) { [weak self, weak divider] _ in
                // queue: .main 保证在主线程投递；probe / divider 都是 @MainActor 视图。
                MainActor.assumeIsolated {
                    guard let self, let divider else { return }
                    self.repositionOverlay(for: divider)
                }
            }
            entry.frameObserver = token
            activeFrameObserverCount += 1
        }

        private func stopObservingFrameChanges(_ entry: ManagedDivider) {
            if let token = entry.frameObserver {
                NotificationCenter.default.removeObserver(token)
                entry.frameObserver = nil
                activeFrameObserverCount -= 1
            }
            entry.divider?.postsFrameChangedNotifications = entry.originalPostsFrameChanged
        }

        /// 只重定位 overlay：判据 / 列归属已由 normalize() 决定，这里不新增也不回收条目。
        private func repositionOverlay(for divider: NSView) {
            guard let entry = managedDividers.first(where: { $0.divider === divider }) else { return }
            guard let splitView = divider.superview as? NSSplitView else { return }
            let scale = window?.backingScaleFactor ?? splitView.window?.backingScaleFactor ?? 2
            _ = position(entry.overlay, for: divider, in: splitView, scale: scale)
        }

        // MARK: - overlay 定位

        /// 把 overlay 挂到 split view、按热区中心做像素对齐并返回它的 frame。
        ///
        /// 像素对齐：中心 x 先量化到 1/scale 网格，再左右各让 0.5pt ⇒ 2x 下两条边
        /// 都落在整数像素上（1pt = 2px，不糊边）。
        private func position(
            _ overlay: MacSplitDividerHairlineView,
            for divider: NSView,
            in splitView: NSSplitView,
            scale: CGFloat
        ) -> NSRect {
            if overlay.superview !== splitView {
                splitView.addSubview(overlay, positioned: .above, relativeTo: divider)
            }
            let safeScale = max(scale, 1)
            let centerX = (divider.frame.midX * safeScale).rounded() / safeScale
            let half = MacSplitDividerHairlineView.thickness / 2
            let frame = NSRect(
                x: centerX - half,
                y: divider.frame.minY,
                width: MacSplitDividerHairlineView.thickness,
                height: divider.frame.height
            )
            if overlay.frame != frame { overlay.frame = frame }
            return frame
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
