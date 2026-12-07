//
//  MacVisualizerView.swift
//  TingFi
//
//  macOS player spectrum visualizer (D4, web 版 Visualizer 对齐——bars 起步)。
//  画 32 段对数频谱条（MacSpectrumAnalyzer 数据，~15fps 发布）。
//  TingFiMac target only.
//
//  2026-12-07 改 NSView 自绘（性能）：原 SwiftUI `Canvas` + `.drawingGroup()` 在
//  每次 levels 发布时都会让**整窗**重新合成——同一台机器、同一 build、1280×800
//  播放中实测「Owned physical footprint (unmapped) (graphics)」85–97MB，而播放器栏
//  （频谱不在画）只有 0–20MB。现在 15fps 数据经 Observation 跟踪回调直接写 NSView，
//  只把这一层标脏重绘，SwiftUI 视图树不再因 levels 失效。
//  视觉口径不变（几何 / 透明度见 MacSpectrumBarsGeometry，逐项照抄旧实现）。
//
//  ⚠️ 改这个文件前先看两条纪律：
//  ① **body 里不许读 `analyzer.levels`**——15fps 属性一旦被 body 追踪，就会回到
//     「每次发布让 SwiftUI 失效」的老路。levels 只走 Coordinator 的
//     `withObservationTracking` 回调（回调里只取快照 → 写 NSView，不碰 SwiftUI 状态）。
//  ② 冻结帧语义不变：`isActive || isFrozen` 才画；暂停时 tap 已摘，levels 保留最后一帧。
//     可见性门控继续走 MacObservationGate + MacWindowVisibilityProbe，窗口不可见即停订阅。
//

import AppKit
import Observation
import SwiftUI

/// 播放页频谱条（数据源 MacSpectrumAnalyzer；未激活且无冻结帧时不画；暂停 = 冻结最后一帧）。
///
/// 颜色跟随设置强调色（web 版强调色语义）：`Color.accentColor` 在 macOS 上跟随
/// 系统强调色而非 App tint，故读 App 根注入的 `\.appAccentColor` 环境值
/// （2026-09-05 改为直读 MacAppearance，2026-09-15 M2 收口为 currentAccentColor；
/// 2026-11-13 改为读环境值——刷新由 `AccentInjector` 的可观察 store 负责）。
struct MacVisualizerView: View {
    /// 频谱分析器（Mac 组合根注入；此处只读低频的 isActive / isFrozen）。
    @Environment(MacSpectrumAnalyzer.self) private var analyzer
    /// 当前强调色：统一读 App 根注入的环境值（由 `AccentInjector` 提供，换色即时跟随）。
    @Environment(\.appAccentColor) private var appAccentColor
    /// 订阅门（视图生命周期 × 窗口可见性）；普通引用类型，见类型注释。
    @State private var gate = MacSpectrumObservationGate()

    var body: some View {
        // ⚠️ 这里只读低频状态（isActive / isFrozen）与强调色；**不读 levels**。
        MacSpectrumBarsView(
            analyzer: analyzer,
            accent: NSColor(appAccentColor),
            isDrawing: analyzer.isActive || analyzer.isFrozen
        )
        // 确定尺寸来自父布局（播放区 420×44）：不给无界 proposal。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 可见性门控：订阅开关 = onAppear ∧ 窗口实际可见（最小化 / 被遮挡 / orderOut 都算不可见）。
        .background {
            MacWindowVisibilityProbe { visible in gate.windowVisibilityChanged(visible) }
        }
        .onAppear {
            gate.bind(analyzer)
            gate.setAppeared(true)
        }
        .onDisappear { gate.setAppeared(false) }
    }
}

/// 频谱条视图的 SwiftUI 包装：只传低频输入（强调色 / 是否绘制）。
///
/// 15fps 的 levels **不经过 SwiftUI 更新周期**：Coordinator 用 Observation 跟踪回调
/// 取快照后直接调 `SpectrumBarsView.apply(levels:accent:)`。
struct MacSpectrumBarsView: NSViewRepresentable {
    /// 频谱分析器（@MainActor；只在 Coordinator 里读 levels）。
    let analyzer: MacSpectrumAnalyzer
    /// 强调色（换色是低频事件，走 updateNSView）。
    let accent: NSColor
    /// `analyzer.isActive || analyzer.isFrozen`：暂停冻结时仍画最后一帧。
    let isDrawing: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SpectrumBarsView {
        let view = SpectrumBarsView(frame: .zero)
        context.coordinator.attach(view: view, analyzer: analyzer, accent: accent, isDrawing: isDrawing)
        return view
    }

    func updateNSView(_ nsView: SpectrumBarsView, context: Context) {
        context.coordinator.attach(view: nsView, analyzer: analyzer, accent: accent, isDrawing: isDrawing)
    }

    static func dismantleNSView(_ nsView: SpectrumBarsView, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// 数据泵：Observation 跟踪 analyzer → 直接写 NSView。
    ///
    /// 为什么不用 `@Observable` 的视图追踪：SwiftUI 的追踪会把失效传播到整棵视图树
    /// （含整窗合成），而频谱只需要自己这一层重画。回调里**不写任何 SwiftUI 状态**，
    /// 因此不会触发视图更新。
    @MainActor
    final class Coordinator {
        private weak var view: SpectrumBarsView?
        private var analyzer: MacSpectrumAnalyzer?
        private var accent: NSColor = .controlAccentColor
        /// 最近一次快照（强调色变化时用它重画，不必等下一帧数据）。
        private var levels: [Float] = []
        private var isDrawing = false
        private var isAttached = false

        /// 视图挂载 / SwiftUI 低频更新（强调色、isActive/isFrozen）。
        func attach(view: SpectrumBarsView, analyzer: MacSpectrumAnalyzer, accent: NSColor, isDrawing: Bool) {
            self.view = view
            self.accent = accent
            self.isDrawing = isDrawing
            isAttached = true
            if self.analyzer !== analyzer {
                self.analyzer = analyzer
                // 换了数据源：重新取快照并 arm（levels 也从新分析器来）。
                refreshFromAnalyzer()
            } else {
                apply()
            }
        }

        /// 视图拆除：停订阅（onChange 里保留的 Task 会看到 isAttached == false 后退出）。
        func detach() {
            isAttached = false
            view = nil
            analyzer = nil
        }

        /// 取一次快照 → 重绘 → 重新 arm。
        ///
        /// onChange 在属性 willSet 时触发，故回调先 hop 回主线程再取快照；取到的是新值。
        private func refreshFromAnalyzer() {
            guard isAttached, let analyzer else { return }
            let snapshot = withObservationTracking {
                (levels: analyzer.levels, isActive: analyzer.isActive, isFrozen: analyzer.isFrozen)
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in self?.refreshFromAnalyzer() }
            }
            levels = snapshot.levels
            isDrawing = snapshot.isActive || snapshot.isFrozen
            apply()
        }

        /// 只把数据交给 NSView（去重在 `SpectrumBarsView.apply` 里做）。
        private func apply() {
            guard let view else { return }
            view.apply(levels: isDrawing ? levels : [], accent: accent)
        }
    }
}

/// 频谱条自绘视图：自己一层直接出画。
///
/// `wantsLayer` + `layerContentsRedrawPolicy = .onSetNeedsDisplay` ⇒ 15fps 的
/// `needsDisplay` 只让这一层重新光栅化（420×44），不沿图层树把整窗标记失效。
final class SpectrumBarsView: NSView {
    private var levels: [Float] = []
    private var accent: NSColor = .controlAccentColor
    /// 上次真正生效的绘制输入（同值不重绘）。
    private var lastState: MacSpectrumRedrawState?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    private func configureLayer() {
        wantsLayer = true
        // 只有 needsDisplay 才重绘（不等同于「每次绘制都重新光栅化整树」）。
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    /// 透明：父视图背景透出（旧 Canvas 也不铺底色）。
    override var isOpaque: Bool { false }

    /// 只读展示，不吃点击（旧 Canvas 同样不拦截鼠标）。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 坐标原点放左上（y 向下），几何公式与旧 SwiftUI Canvas 逐像素一致。
    override var isFlipped: Bool { true }

    /// 应用一帧数据；输入没变就不重绘。
    func apply(levels: [Float], accent: NSColor) {
        let resolved = accent.usingColorSpace(.sRGB) ?? accent
        let state = MacSpectrumRedrawState(
            levels: levels,
            accentComponents: [
                resolved.redComponent,
                resolved.greenComponent,
                resolved.blueComponent,
                resolved.alphaComponent,
            ]
        )
        guard MacSpectrumRedrawState.needsRedraw(from: lastState, to: state) else { return }
        lastState = state
        self.levels = levels
        self.accent = resolved
        needsDisplay = true
    }

    /// 尺寸变化要重画（`.onSetNeedsDisplay` 不会在 bounds 变化时自动重绘）。
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = bounds.size
        let bars = MacSpectrumBarsGeometry.bars(levels: levels, size: size)
        guard !bars.isEmpty else { return }
        context.setShouldAntialias(true)
        // 一次取色 + 逐条改 alpha：避免每帧为 32 根条各分配一个 NSColor。
        context.setFillColor(accent.cgColor)
        for bar in bars {
            context.setAlpha(bar.opacity)
            context.addPath(
                CGPath(
                    roundedRect: bar.rect,
                    cornerWidth: bar.cornerRadius,
                    cornerHeight: bar.cornerRadius,
                    transform: nil
                )
            )
            context.fillPath()
        }
        context.setAlpha(1)
    }
}

/// 频谱订阅门：视图生命周期（onAppear/onDisappear）× 窗口可见性的合成。
///
/// 为什么用普通引用类型而不是 `@State Bool`：窗口探针的回调发生在 SwiftUI 更新周期内，
/// 在那里写 SwiftUI 状态会触发「Modifying state during view update」。
/// `setObserved` 幂等且不发布，按需调用即可。
@MainActor
final class MacSpectrumObservationGate {
    private weak var analyzer: MacSpectrumAnalyzer?
    private var isAppeared = false
    /// 探针尚未回报时按可见处理：拿不到窗口不能把频谱框死（`viewDidMoveToWindow` 会立即回报）。
    private var isWindowVisible = true
    /// 上次真正写给 analyzer 的值（去重，避免重复调用）。
    private var applied: Bool?

    nonisolated init() {}

    func bind(_ analyzer: MacSpectrumAnalyzer) {
        self.analyzer = analyzer
        apply()
    }

    func setAppeared(_ appeared: Bool) {
        isAppeared = appeared
        apply()
    }

    func windowVisibilityChanged(_ visible: Bool) {
        isWindowVisible = visible
        apply()
    }

    private func apply() {
        let observed = isAppeared && isWindowVisible
        guard observed != applied else { return }
        applied = observed
        analyzer?.setObserved(observed)
    }
}
