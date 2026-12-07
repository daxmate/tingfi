//
//  MacSpectrumBarsGeometry.swift
//  TingFi
//
//  TingFiMac target only.
//
//  频谱条几何 / 不透明度 / 重绘判据（2026-12-07 频谱改 NSView 自绘）。
//
//  为什么单独成文件：这三样都是纯计算，必须能被 TingFiMacTests 直接编入单测
//  （该 target 不链接 App，习惯是直接编入被测源文件）。本文件不 import
//  AppKit/SwiftUI —— 真正的绘制（SpectrumBarsView）在 MacVisualizerView.swift。
//
//  几何与透明度逐项照抄旧 SwiftUI Canvas 路径（换绘制层不改视觉）：
//    间距 2；条宽 = max(1, (width - 2·(n-1)) / n)；
//    条高 = max(2, level·height) 且底对齐；圆角 = 条宽/2；
//    不透明度 = 0.35 + 0.65·min(1, level·1.4)。
//

import CoreGraphics

/// 一根频谱条的绘制参数（坐标原点在左上、y 向下，与绘制侧 flipped 视图一致）。
struct MacSpectrumBar: Equatable {
    /// 条的矩形。
    let rect: CGRect
    /// 圆角半径（= 条宽 / 2）。
    let cornerRadius: CGFloat
    /// 不透明度（0.35...1）。
    let opacity: CGFloat
}

/// 频谱条布局（纯函数；口径与旧 Canvas 实现一致）。
enum MacSpectrumBarsGeometry {
    /// 条间距（pt）。
    static let spacing: CGFloat = 2
    /// 最小条高（pt）：静音段也留一条细线，不与背景混在一起。
    static let minBarHeight: CGFloat = 2

    /// 条宽：`max(1, (width - spacing·(n-1)) / n)`；没有条时为 0。
    static func barWidth(count: Int, width: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        return max(1, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// 不透明度：`0.35 + 0.65 · min(1, level·1.4)`（能量越高越实）。
    static func opacity(for level: Float) -> CGFloat {
        CGFloat(0.35 + 0.65 * min(1, Double(level) * 1.4))
    }

    /// 全部条（底对齐）；没有频段或尺寸无效 → 空数组（不画）。
    static func bars(levels: [Float], size: CGSize) -> [MacSpectrumBar] {
        guard !levels.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let width = barWidth(count: levels.count, width: size.width)
        return levels.enumerated().map { index, level in
            let height = max(minBarHeight, CGFloat(level) * size.height)
            let rect = CGRect(
                x: CGFloat(index) * (width + spacing),
                y: size.height - height,
                width: width,
                height: height
            )
            return MacSpectrumBar(rect: rect, cornerRadius: width / 2, opacity: opacity(for: level))
        }
    }
}

/// 重绘判据：值没变就不重绘。
///
/// 15fps 发布与 SwiftUI 更新可能在同一帧里重复写同值；每次 `needsDisplay`
/// 都要重新光栅化这一层，去重是低成本高收益。
struct MacSpectrumRedrawState: Equatable {
    /// 频段能量快照。
    var levels: [Float]
    /// 强调色的 sRGB 分量（r, g, b, a）——同一颜色不同 NSColor 实例也算同值。
    var accentComponents: [CGFloat]

    /// 是否需要重绘：首次（`previous == nil`）或任一分量变化。
    static func needsRedraw(from previous: Self?, to current: Self) -> Bool {
        previous != current
    }
}
