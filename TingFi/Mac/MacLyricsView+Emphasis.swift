//
//  MacLyricsView+Emphasis.swift
//  TingFi
//
//  `MacLyricsView` 的切句过渡（emphasis 插值）与两个 ViewModifier（2026-09-21 从 `MacLyricsView.swift` 纯搬家，零行为/UI 变化）。
//
//  ⚠️ 可见性：被主片或其它分区文件引用的成员为 internal（原 `private`）。
//

import AppKit
import SwiftUI

// MARK: - 切句过渡（emphasis 逐帧插值）

/// 分段线性插值：节点按 emphasis 降序给出，超出两端取端值。
/// 每个节点值 = 改前（3ff6474）该档位的静态渲染值，故静态效果不变，只有节点之间才插值。
private func lyricLerp(_ value: Double, _ nodes: [(Double, Double)]) -> Double {
    // 单一实现：`LyricsCenterMetrics.lerp`（同一文件被 macOS / iOS 共用），避免两份插值漂移。
    LyricsCenterMetrics.lerp(value, nodes)
}

/// 0.66 → 1.0 的归一化进度：只有这一段跨色相（语义色 → accent），低段只动 alpha。
private func lyricEmphasisProgress(_ emphasis: Double) -> CGFloat {
    CGFloat(min(max((emphasis - 0.66) / 0.34, 0), 1))
}

/// 语义色 → accent 的跨档位混色（fraction 0 = 语义色，1 = accent）。
/// 用 NSColor.blended(withFraction:of:)：`Color.mix` 是 macOS 15+ API（2026-09-18 部署目标由 13.0 提到 14.0，本条结论不变，仍用不了）。
private func blendSemantic(
    _ base: NSColor,
    alpha: CGFloat,
    with accent: Color,
    fraction: CGFloat
) -> Color {
    let clamped = min(max(fraction, 0), 1)
    guard let from = base.withAlphaComponent(alpha).usingColorSpace(.sRGB),
          let to = NSColor(accent).usingColorSpace(.sRGB),
          let mixed = from.blended(withFraction: clamped, of: to)
    else { return accent }
    return Color(nsColor: mixed)
}

/// 行强调度（0…1，1 = 当前行）：Animatable —— 字号/颜色/阴影随过渡值逐帧插值，
/// 替代「字号瞬间跳变（SwiftUI 不插值 Font）+ 两条曲线不同步」的急促观感（2026-09-13 用户反馈）。
/// 字重不可插值 → 按 emphasis 阈值切换（切换点前后字号/透明度正在连续变化，视觉上被掩盖）。
/// 透明度/缩放/行距作用于整行（含译文行）→ 由下面的 static 方法供行容器调用。
/// 分片：跨文件可见（原 private）
struct LyricLineEmphasis: ViewModifier, Animatable {
    /// 0…1
    var emphasis: Double
    let accent: Color
    let fontScale: CGFloat
    let karaoke: Bool
    /// 阅读态（用户拍板 2026-10-12）：普通模式用户手动滚动后为 true → 关距离分级灰度 + 正常字号；
    /// 跟唱模式恒 false（不受影响）。
    let reading: Bool

    /// 关键：让 emphasis 可插值 → body 逐帧重算 → 字号连续变化。
    /// Animatable 是 nonisolated 协议、ViewModifier 是主 actor 隔离的；显式 nonisolated
    /// 才能让 witness 落在协议要求的那一侧（Swift 6 的 ConformanceIsolation 检查）。
    nonisolated var animatableData: Double {
        get { emphasis }
        set { emphasis = newValue }
    }

    func body(content: Content) -> some View {
        content
            // 字号随 animatableData 逐帧插值（视觉要求：高亮行平滑放大 / 缩小）。
            // 行高在动画中会连续变化 → 居中由「滚动时机 + 落定后重锚」保证，不靠冻结布局。
            .font(
                Self.lineFont(
                    emphasis: emphasis,
                    karaoke: karaoke,
                    reading: reading,
                    fontScale: fontScale
                )
            )
            .foregroundColor(mainColor)
            // 空阴影不进修饰符：radius 0 / clear 时挂的是「不产生任何像素」的图层参数，
            // 每行最多 3 个、每拍都参与合成树；不挂与挂透明阴影逐像素一致（见 LyricGlowShadow）。
            .modifier(LyricGlowShadow(radius: shadowRadius, color: shadowColor, enabled: drawsShadow))
    }

    /// 插值字体：emphasis 逐帧传入（`LyricsCenterMetrics.fontSize` 是分段线性插值），
    /// 字重不可插值 → 按阈值切换；`reading` 时字号固定为正常大小那一档。
    @MainActor
    static func lineFont(
        emphasis: Double,
        karaoke: Bool,
        reading: Bool,
        fontScale: CGFloat
    ) -> Font {
        // 走 `CachedFont`（@MainActor，TingFiMac target only）：同一 size + weight 复用同一个
        // `Font` 值，避免每次 SwiftUI 重建再生成一份字体（2026-12-05 逐帧开销背景）。
        CachedFont.system(
            size: LyricsCenterMetrics.fontSize(
                emphasis: emphasis,
                karaoke: karaoke,
                reading: reading,
                fontScale: fontScale
            ),
            weight: lineWeight(emphasis: emphasis, karaoke: karaoke, reading: reading)
        )
    }

    /// 字重不可插值 → 按 emphasis 阈值切换（切换点前后颜色/透明度连续变化，视觉上被掩盖）。
    static func lineWeight(emphasis: Double, karaoke: Bool, reading: Bool) -> Font.Weight {
        // 阅读态：当前行加粗保留、其余统一 semibold（正常大小那一档；emphasis 1.0 = 当前行）
        if reading { return emphasis > 0.85 ? .bold : .semibold }
        if karaoke { return emphasis > 0.85 ? .bold : .regular }
        if emphasis > 0.85 { return .bold }
        if emphasis > 0.45 { return .semibold }
        return .medium
    }

    // MARK: 行级度量（透明度/缩放/行距作用于整行，含译文行）

    /// 整行透明度（节点值 = 改前的 mainOpacity；跟唱 1.0 / 0.8）
    static func lineOpacity(_ emphasis: Double, karaoke: Bool, reading: Bool) -> Double {
        if reading { return 1.0 } // 阅读态：整行全亮（关灰度）
        if karaoke {
            return lyricLerp(emphasis, [(1.0, 1.0), (0.66, 0.8)])
        }
        return lyricLerp(
            emphasis,
            [(1.0, 1.0), (0.66, 0.9), (0.40, 0.6), (0.20, 0.3), (0.08, 0.15)]
        )
    }

    /// 整行缩放（节点值 = 改前的 lineScale；跟唱不缩放）
    static func lineScale(_ emphasis: Double, karaoke: Bool, reading: Bool) -> CGFloat {
        if reading { return 1.0 } // 阅读态：不缩放（用户定）
        guard !karaoke else { return 1.0 }
        return CGFloat(lyricLerp(emphasis, [(1.0, 1.02), (0.66, 0.97), (0.40, 0.94)]))
    }

    /// 整行垂直内边距（逐帧插值：1.0 → 24 / 0.66 及更远 → 16；跟唱固定 18）。
    /// 必须放在行的 `.animation(value: emphasis)` **内层**才会随动画连续变化。
    static func linePadding(_ emphasis: Double, karaoke: Bool) -> CGFloat {
        guard !karaoke else { return 18 }
        return CGFloat(lyricLerp(emphasis, [(1.0, 24), (0.66, 16)]))
    }

    // MARK: 主行样式

    /// 颜色：≤0.66 只插值 primary 的 alpha（0.75 / 0.40 / 0.18），>0.66 才由 primary 混向 accent
    private var mainColor: Color {
        // 阅读态：全亮、不分级（当前行 accent + 加粗高亮，其余 primary）
        if reading { return emphasis > 0.85 ? accent : .primary }
        let fraction = lyricEmphasisProgress(emphasis)
        if karaoke {
            guard fraction > 0 else { return .primary.opacity(0.8) }
            return blendSemantic(.labelColor, alpha: 0.8, with: accent, fraction: fraction)
        }
        guard fraction > 0 else {
            let alpha = lyricLerp(emphasis, [(0.66, 0.75), (0.40, 0.4), (0.20, 0.18), (0.08, 0.18)])
            return .primary.opacity(alpha)
        }
        return blendSemantic(.labelColor, alpha: 0.75, with: accent, fraction: fraction)
    }

    /// 阴影：只有 0.66 → 1.0 段出现（1.0 → 半径 20 / accent 0.5，节点之下 → 0 / clear）
    /// 阴影半径量化到 1pt 整数档：原值逐帧插值 20 → 0（连续小数）→ 量化后 21 个整数档；
    /// 两端 20 / 0 保持不变。阴影是渲染参数，与字号解耦，1pt 档视觉无差别。
    private var shadowRadius: CGFloat {
        guard !karaoke else { return 0 }
        let radius = lyricLerp(emphasis, [(1.0, 20), (0.66, 0)])
        return radius.rounded()
    }

    private var shadowColor: Color {
        guard !karaoke else { return .clear }
        return accent.opacity(0.5 * Double(lyricEmphasisProgress(emphasis)))
    }

    /// 是否真的需要 `.shadow`：radius 量化后为 0（emphasis ≤ 0.66 段）或颜色 clear（跟唱）时
    /// 阴影不产生任何可见像素 —— 直接不挂修饰符。判据只读本类已有的两个派生值，不改公式。
    private var drawsShadow: Bool {
        guard !karaoke, shadowRadius > 0 else { return false }
        return lyricEmphasisProgress(emphasis) > 0
    }
}

/// 条件挂载的 `.shadow`：`enabled == false` 时渲染结果与「挂一个透明空阴影」逐像素一致
/// （radius 0 不模糊、颜色 clear 不着色），但不再给每行每帧留一份阴影合成参数。
struct LyricGlowShadow: ViewModifier {
    let radius: CGFloat
    let color: Color
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.shadow(color: color, radius: radius)
        } else {
            content
        }
    }
}

/// 译文行强调：与主行同一套路（节点值照旧：当前 16 / 距离 1 14 / 更远 13；
/// 跟唱 当前 16 / 其余 14），字号与颜色都按 emphasis 插值、字号 ×fontScale。
/// 整行透明度/缩放仍由行容器统一施加。
/// 分片：跨文件可见（原 private）
struct LyricTranslationEmphasis: ViewModifier, Animatable {
    /// 次要行层级：译文（原档）/ 罗马音（同一套插值，比译文小一档）
    enum Tier {
        case translation
        case roman
    }

    var emphasis: Double
    let accent: Color
    let fontScale: CGFloat
    let karaoke: Bool
    /// 阅读态（同 LyricLineEmphasis 口径）
    let reading: Bool
    var tier: Tier = .translation

    nonisolated var animatableData: Double {
        get { emphasis }
        set { emphasis = newValue }
    }

    func body(content: Content) -> some View {
        content
            // 同主行：字号跟随 animatableData 逐帧插值（`fontSize` 本身就是分段线性插值）。
            .font(
                Self.font(
                    emphasis: emphasis,
                    karaoke: karaoke,
                    reading: reading,
                    fontScale: fontScale,
                    tier: tier
                )
            )
            .foregroundColor(color)
    }

    /// 插值字体：emphasis 逐帧传入（字号表按分段线性插值）。
    @MainActor
    static func font(
        emphasis: Double,
        karaoke: Bool,
        reading: Bool,
        fontScale: CGFloat,
        tier: Tier
    ) -> Font {
        // 同主行：走 `CachedFont` 复用同一 `Font` 值。
        CachedFont.system(size: fontSize(
            emphasis: emphasis,
            karaoke: karaoke,
            reading: reading,
            fontScale: fontScale,
            tier: tier
        ))
    }

    /// 字号阶梯：译文与罗马音共用这一张表（罗马音整体小一档）。
    /// 表本体在 `LyricsCenterMetrics.secondaryFontSize`（同一口径：返回前量化到 `fontSizeQuantum`，
    /// 封顶 CoreText 的字体 / 字形缓存）；这里只做 tier → roman 的转译。
    static func fontSize(
        emphasis: Double,
        karaoke: Bool,
        reading: Bool,
        fontScale: CGFloat,
        tier: Tier
    ) -> CGFloat {
        LyricsCenterMetrics.secondaryFontSize(
            emphasis: emphasis,
            karaoke: karaoke,
            reading: reading,
            fontScale: fontScale,
            roman: tier == .roman
        )
    }

    private var color: Color {
        if reading { return .secondary } // 阅读态：译文/罗马音全亮，不再叠加 opacity
        let fraction = lyricEmphasisProgress(emphasis)
        if karaoke {
            guard fraction > 0 else { return .secondary.opacity(0.7) }
            return blendSemantic(
                .secondaryLabelColor,
                alpha: 0.7,
                with: accent.opacity(0.95),
                fraction: fraction
            )
        }
        guard fraction > 0 else {
            let alpha = lyricLerp(emphasis, [(0.66, 0.85), (0.40, 0.5), (0.20, 0.25)])
            return .secondary.opacity(alpha)
        }
        return blendSemantic(
            .secondaryLabelColor,
            alpha: 0.85,
            with: accent.opacity(0.95),
            fraction: fraction
        )
    }
}

// MARK: - 单行歌词（值类型 + Equatable）

/// 单行歌词视图（从 `MacLyricsView.lyricLineView` 抽出为独立值类型）。
///
/// 为什么需要（2026-12-07，第三轮内存/CPU 瘦身）：播放 tick 以 4Hz 驱动 `MacLyricsView.body`
/// 重算，每拍都会把全部 N 行重新求值并重新布局；但每拍真正变化的只有「当前行 + 相邻几行」。
/// 父视图用 `LyricRow(...).equatable()` 包一层 → 输入完全未变的行**跳过 body 与布局**
/// （`_EquatableView` 只在 `==` 为 false 时才求值）。
///
/// 不变式：`==` 必须覆盖**全部影响渲染的输入**（形状契约 `LyricRowEquatableContractTests` 锁住）。
/// 新增渲染输入字段时同步进 `==`，否则该字段变化会被静默吞掉。
/// 引用 / 闭包（`probe`、`onTap`）不参与比较：它们不改变任何像素，且引用本身在父视图生命周期内稳定。
struct LyricRow: View, Equatable {
    let line: LyricsLine
    let index: Int
    let isActive: Bool
    /// 行强调度（0…1）：由父视图按 `MacLyricsView.emphasisValue` 同一公式算好，这里只透传，不改公式。
    let emphasis: Double
    /// 阅读态（普通模式手动滚动后）：关距离分级灰度 + 正常字号（口径同父视图）
    let reading: Bool
    /// 跟唱模式（影响字号表 / 颜色 / padding / 阴影 / AB 端点圆点）
    let karaoke: Bool
    let fontScale: CGFloat
    let showRoman: Bool
    let showTranslation: Bool
    /// 视口高度：只给高亮行几何探针算「中心 − 视口中心」用
    let viewportHeight: CGFloat
    /// AB 循环端点（无 AB 时 nil；`a` 恒有值、`b` 等选终点时为 nil）
    let abA: Int?
    let abB: Int?
    /// App 强调色（父视图读环境值后显式传入，并参与 `==`）。
    /// 为什么必须进 `==`：`.equatable()` 的短路只看视图值；若行内自读环境，用户换主题色时
    /// 视图值仍相等 → 该行可能不重建，颜色停留在旧主题（真实可触发的视觉回归）。
    let accent: Color
    /// 高亮行居中探针（引用类型：几何回调写、滚动回调读）—— 不参与相等比较
    let probe: LyricsCenterMetrics.Probe
    /// 点击行（跟唱 = 跳句 / 设 AB 终点；普通 = 跳转并恢复跟随）—— 不参与相等比较
    let onTap: () -> Void

    /// 相等 = 全部影响渲染的输入未变。
    /// 逐个比较**源字段**：`accent` 是环境源值（必须比较），而不是 Emphasis 里混出的派生 Color
    /// （派生的混色不参与视图值相等，也不该拿它当渲染事实）。
    nonisolated static func == (lhs: LyricRow, rhs: LyricRow) -> Bool {
        lhs.line == rhs.line
            && lhs.index == rhs.index
            && lhs.isActive == rhs.isActive
            && lhs.emphasis == rhs.emphasis
            && lhs.reading == rhs.reading
            && lhs.karaoke == rhs.karaoke
            && lhs.fontScale == rhs.fontScale
            && lhs.showRoman == rhs.showRoman
            && lhs.showTranslation == rhs.showTranslation
            && lhs.viewportHeight == rhs.viewportHeight
            && lhs.abA == rhs.abA
            && lhs.abB == rhs.abB
            && lhs.accent == rhs.accent
    }

    var body: some View {
        VStack(spacing: DesignTokens.space4) {
            Text(line.displayText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .modifier(
                    LyricLineEmphasis(
                        emphasis: emphasis,
                        accent: accent,
                        fontScale: fontScale,
                        karaoke: karaoke,
                        reading: reading
                    )
                )

            if showRoman, let roman = line.displayRoman, !roman.isEmpty {
                Text(roman)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .modifier(
                        LyricTranslationEmphasis(
                            emphasis: emphasis,
                            accent: accent,
                            fontScale: fontScale,
                            karaoke: karaoke,
                            reading: reading,
                            tier: .roman
                        )
                    )
            }

            if showTranslation, let translation = line.displayTranslation, !translation.isEmpty {
                Text(translation)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .modifier(
                        LyricTranslationEmphasis(
                            emphasis: emphasis,
                            accent: accent,
                            fontScale: fontScale,
                            karaoke: karaoke,
                            reading: reading
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DesignTokens.space32)
        // 垂直 padding 在动画修饰符**内层** → 随 emphasis 逐帧插值（视觉要求：行高平滑变化）。
        .padding(.vertical, LyricLineEmphasis.linePadding(emphasis, karaoke: karaoke))
        .id(index)
        .scaleEffect(LyricLineEmphasis.lineScale(emphasis, karaoke: karaoke, reading: reading), anchor: .center)
        .opacity(LyricLineEmphasis.lineOpacity(emphasis, karaoke: karaoke, reading: reading))
        // 行强调由播放 tick 驱动的 body 重算得出（不是用户事件）→ 靠 .animation(value:) 触发，
        // 与滚屏共用同一条曲线（不要再套 withAnimation）
        .animation(MacLyricsView.lyricAnimation, value: emphasis)
        // 几何探针**只挂高亮行**：非高亮行的读数本来就被 recordCenter 的 `guard isActive` 丢弃，
        // 却仍要为每行实例化一个 GeometryReader 并监听 midY。高亮切换时探针挂载即 onAppear 记录一次。
        .background {
            if isActive {
                ActiveRowCenterProbe(probe: probe, viewportHeight: viewportHeight)
            }
        }
        .contentShape(Rectangle())
        // 单击行：跟唱模式 = 跳转 / 等选终点 = 设 B（决策统一走 KaraokeController.clickLine）；
        // 普通模式 = 跳到该行播放（KaraokeController.seekToLyricLine）并恢复自动跟随。
        // 普通 onTapGesture：页面级 highPriorityGesture 双击（放大）优先，
        // 单击等双击窗口判定失败后触发（与 iOS 结构一致）
        .onTapGesture {
            onTap()
        }
        // 对齐 iOS LyricsView：AB 激活时端点行加 accentColor 小圆点
        .overlay(alignment: .trailing) {
            if karaoke, let a = abA, index == a || index == abB {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .padding(.trailing, DesignTokens.space24)
            }
        }
    }
}

// MARK: - 高亮行几何探针

/// 高亮行几何探针：写入实测偏移 / 行高（供「落定后重锚」判定与诊断）。
///
/// 只在 `isActive` 时由 `LyricRow` 挂载 —— 非高亮行完全不实例化 `GeometryReader`。
/// 语义与改前 `MacLyricsView.recordCenter` 完全一致：仍然写 `probe.delta` / `probe.rowHeight`，
/// 仍然在 onAppear（= 行首次出现 / 刚变高亮时探针挂载）与 midY 变化时记录。
struct ActiveRowCenterProbe: View {
    let probe: LyricsCenterMetrics.Probe
    let viewportHeight: CGFloat

    var body: some View {
        GeometryReader { rowProxy in
            Color.clear
                .onAppear { record(rowProxy) }
                .onChange(
                    of: rowProxy.frame(in: .named(LyricsCenterMetrics.coordinateSpaceName)).midY
                ) { _, _ in
                    record(rowProxy)
                }
        }
    }

    /// 实测整行 frame（含 padding / 译文 / 罗马音）：占位与诊断都用它，不再靠档位公式估算。
    private func record(_ rowProxy: GeometryProxy) {
        let frame = rowProxy.frame(in: .named(LyricsCenterMetrics.coordinateSpaceName))
        probe.delta = frame.midY - viewportHeight / 2
        probe.rowHeight = frame.height
    }
}
