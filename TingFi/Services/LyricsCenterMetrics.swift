//
//  LyricsCenterMetrics.swift
//  TingFi
//
//  歌词高亮行垂直居中：行高 / 占位 / 目标档位字号的**纯函数**（macOS `MacLyricsView` 与 iOS `LyricsView` 共用）。
//  背景（2026-11-22）：切句时字号与 padding 曾随 emphasis 逐帧插值，`scrollTo` 按旧布局算偏移 → 高亮行偏上；
//  现在字号 / padding 一律按**目标档位**直接取值（布局同帧落定），滚动在布局落定后执行并做一次幂等校正。
//

import CoreGraphics
import Foundation

enum LyricsCenterMetrics {
    /// 高亮行居中的最新实测偏移（引用类型：几何回调写、滚动回调读）。
    final class Probe: @unchecked Sendable {
        /// 高亮行中心 − 视口中心（pt）；尚未测得时为 nil。
        var delta: CGFloat?
        /// 高亮行实测 frame 高度（含 padding / 译文 / 罗马音）；尚未测得时为 nil。
        var rowHeight: CGFloat?
        init() {}
    }

    /// 面板布局实测（引用类型：布局放置子视图时写、面板渲染读）。
    ///
    /// 为什么需要：面板高度现在由「容器实测高 − 面板上方内容实测高」决定（见
    /// `MacPlaybackGate.availableLyricsHeight`），这个值只在布局里算得出来。
    /// View 层不持 `.shared`（结构性预算基线不动）：实例由宿主创建，交给布局读。
    final class PanelGeometry: @unchecked Sendable {
        /// 面板可用高度上限（布局实测：容器高 − 面板上方内容实测高）
        var availableHeight: CGFloat = 0
        init() {}
    }

    /// 系统字体的行高近似（ascender - descender + leading ≈ 1.2em）。
    static let lineHeightRatio: CGFloat = 1.2
    /// 滚动后「布局已落定」的幂等校正延迟（秒）。
    static let settleCorrectionDelay: TimeInterval = 0.05
    /// 动画落定后重锚的补滚时机（秒）与容差（pt）：字号 / padding 逐帧插值使行高在动画中变化，
    /// 首次 scrollTo 按当时布局算偏移 → 落定后可能仍偏一点。只在 |delta| > 容差时补滚。
    static let settleReanchorDelays: [TimeInterval] = [0.45, 0.90]
    static let settleReanchorTolerance: CGFloat = 0.5
    /// 居中几何测量用的命名坐标空间。
    static let coordinateSpaceName = "lyrics"

    /// 字号量化步长（pt）。
    ///
    /// 为什么需要（2026-12-06 实测）：CoreText 对**每个唯一字号**各缓存一份字体与字形轮廓
    /// （TFPFont / CGFont / cacheStrike / THVARTable），进程级不回收；而高亮字号是逐帧连续插值的
    /// 小数，macOS 全屏歌词播放 11 分钟 CGPath 1,978 → 13,836（约 1,078/分钟）。
    /// 量化到 0.5pt 的整数倍 → 唯一字号数被「档位跨度 / 0.5」封顶，缓存条目随之有界。
    /// 0.5pt 在 16–26pt 区间内肉眼不可辨，视觉只表现为档位之间少几次分档。
    static let fontSizeQuantum: CGFloat = 0.5

    /// 量化到 `fontSizeQuantum` 的整数倍（乘完 fontScale 之后调用，保证输出全是步长整数倍）。
    static func quantizedFontSize(_ value: CGFloat) -> CGFloat {
        let quantum = fontSizeQuantum
        return (value / quantum).rounded() * quantum
    }

    /// 颜色 / 混色 fraction 的量化步长（1/32）。
    ///
    /// 为什么需要（2026-12-07 真机实测，xhome，Debug 可 attach）：播放两分钟内 CGPath +485、
    /// CTRun +85、NSCTFont +70、`ResolvedStyledText.StringDrawing` +69；而播放 tick = 4 次/秒
    /// ⇒ 两分钟 480 次，**增量与 tick 数一一对应**。字号已于 2026-12-06 量化到 0.5pt，颜色却仍是
    /// 逐帧连续插值（alpha / 语义色→accent 的混色 fraction）→ 每帧给文本一个新颜色，SwiftUI /
    /// CoreText 按「字体 + 颜色」各建一份文本渲染缓存，进程级不回收，是持续斜率的剩余来源。
    /// 量化到 1/32 ⇒ 唯一颜色数从「无穷」压到 ≤ 33，缓存条目随之有界。
    /// 1/32 = 0.03125 的相邻档差在 0…1 的 alpha / 混色区间内肉眼不可辨。
    static let colorFractionQuantum: CGFloat = 1.0 / 32.0

    /// 混色 fraction 量化到 `colorFractionQuantum` 的整数倍（先 clamp 到 0…1）。
    /// 端点必须精确：0 → 0、1 → 1（`(1 / quantum).rounded() * quantum` 的浮点误差用末次 clamp 抹平）。
    static func quantizedColorFraction(_ value: CGFloat) -> CGFloat {
        let quantum = colorFractionQuantum
        let clamped = min(1, max(0, value))
        let steps = (clamped / quantum).rounded()
        return min(1, max(0, steps * quantum))
    }

    /// 同一口径的 alpha 量化（返回 Double，与 `lerp` 的返回类型对齐，供 `.opacity(_:)` 直接用）。
    static func quantizedAlpha(_ value: Double) -> Double {
        let quantum = Double(colorFractionQuantum)
        let clamped = min(1, max(0, value))
        let steps = (clamped / quantum).rounded()
        return min(1, max(0, steps * quantum))
    }

    /// 高亮行字号（× fontScale）：分段线性插值（节点 = 改前的静态档位值）。
    /// 普通 1.0 → 26 / 0.66 → 19 / 0.40 及更远 → 16；跟唱 1.0 → 22 / 0.66 及更远 → 19。
    /// ⚠️ 逐帧插值是视觉要求（高亮行平滑放大 / 缩小），居中靠滚动时机 + 落定后重锚。
    /// 返回前量化到 `fontSizeQuantum`（见该常量：封顶 CoreText 的字体 / 字形缓存条目）。
    static func fontSize(emphasis: Double, karaoke: Bool, fontScale: CGFloat) -> CGFloat {
        let base = karaoke
            ? lerp(emphasis, [(1.0, 22), (0.66, 19)])
            : lerp(emphasis, [(1.0, 26), (0.66, 19), (0.40, 16)])
        return quantizedFontSize(CGFloat(base) * fontScale)
    }

    /// 阅读态（普通模式手动滚动后）字号 = 正常大小下一档（19），不随距离分级。
    /// 同样量化（fontScale 非整数时 19 × scale 会落在步长之间）。
    static func fontSize(emphasis: Double, karaoke: Bool, reading: Bool, fontScale: CGFloat) -> CGFloat {
        reading
            ? quantizedFontSize(19 * fontScale)
            : fontSize(emphasis: emphasis, karaoke: karaoke, fontScale: fontScale)
    }

    /// 次要行（译文 / 罗马音）字号：与主行同一口径（返回前量化到 `fontSizeQuantum`）。
    /// 节点值 = 改前的静态档位，逐帧只在节点之间插值：
    ///   译文 1.0 → 16 / 0.66 → 14 / 0.20 及更远 → 13（跟唱 16 / 14）；
    ///   罗马音整体小一档：14 / 12 / 11（跟唱 14 / 12）；
    ///   阅读态：译文 14 / 罗马音 12（正常大小那一档），不随距离分级。
    /// 为什么量化（2026-12-06 真机复测）：文案行同样逐帧插值 → 每个小数各建一份字体 / 字形缓存，
    /// 主行量化后仍在涨（TFPFont 86 → 112、CGFont 54 → 67）就是这条漏网。
    static func secondaryFontSize(
        emphasis: Double,
        karaoke: Bool,
        reading: Bool,
        fontScale: CGFloat,
        roman: Bool
    ) -> CGFloat {
        if reading { return quantizedFontSize((roman ? 12 : 14) * fontScale) }
        let table: [(Double, Double)]
        switch (karaoke, roman) {
        case (true, false): table = [(1.0, 16), (0.66, 14)]
        case (true, true): table = [(1.0, 14), (0.66, 12)]
        case (false, false): table = [(1.0, 16), (0.66, 14), (0.20, 13)]
        case (false, true): table = [(1.0, 14), (0.66, 12), (0.20, 11)]
        }
        return quantizedFontSize(CGFloat(lerp(emphasis, table)))
    }

    /// 行上下内边距（点，不乘 fontScale）：普通分段线性插值 1.0 → 24 / 0.66 及更远 → 16；跟唱 18。
    static func verticalPadding(emphasis: Double, karaoke: Bool) -> CGFloat {
        guard !karaoke else { return 18 }
        return CGFloat(lerp(emphasis, [(1.0, 24), (0.66, 16)]))
    }

    /// 分段线性插值：节点按 emphasis 降序给出，超出两端取端值（与 `MacLyricsView+Emphasis` 同口径）。
    static func lerp(_ value: Double, _ nodes: [(Double, Double)]) -> Double {
        guard let first = nodes.first, let last = nodes.last else { return value }
        if value >= first.0 { return first.1 }
        if value <= last.0 { return last.1 }
        for index in 1 ..< nodes.count {
            let upper = nodes[index - 1]
            let lower = nodes[index]
            guard value >= lower.0 else { continue }
            let span = upper.0 - lower.0
            guard span > 0 else { return upper.1 }
            let fraction = (value - lower.0) / span
            return lower.1 + (upper.1 - lower.1) * fraction
        }
        return last.1
    }

    /// 单行文本行高（近似）。
    static func lineHeight(fontSize: CGFloat) -> CGFloat {
        (fontSize * lineHeightRatio).rounded(.up)
    }

    /// 高亮行半高 = (行高 + 2×padding)/2，取当前档位。
    static func rowHalfHeight(emphasis: Double, karaoke: Bool, fontScale: CGFloat) -> CGFloat {
        let font = fontSize(emphasis: emphasis, karaoke: karaoke, fontScale: fontScale)
        let padding = verticalPadding(emphasis: emphasis, karaoke: karaoke)
        return (lineHeight(fontSize: font) + 2 * padding) / 2
    }

    /// 顶部 / 底部占位：视口一半减去高亮行半高，小视口归零。
    static func topInset(viewportHeight: CGFloat, rowHalfHeight: CGFloat) -> CGFloat {
        max(viewportHeight / 2 - rowHalfHeight, 0)
    }
}
