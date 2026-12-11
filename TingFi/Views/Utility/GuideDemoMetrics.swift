//
//  GuideDemoMetrics.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示沙盒的几何与缩放常量）
//
//  200×434 沙盒的统一口径：真实 393×852 机型按 ×0.51 缩到沙盒（recon §8）。
//  真实 App 的几何值一律写成 DemoPhoneMetrics.s(56) 这种形态，禁止裸字面量。
//  播放页（封面 / 控制区 / 展开面板）的几何已移到 PlayerChromeLayout（真机组件同源），
//  演示命中表见 GuideDemoPlayer.swift 的 DemoPlayerChrome（真机 pt）。
//  分镜相位工具（ramp / ease / outQuint / backOut）也在这里，Scenes 与状态机共用。
//
//  批 E 收口（2026-12-11）：退役的沙盒常量已删，沙盒几何现在只服务：
//    · 外壳手势入口的换算：canvasPoint / canvasRect / canvasScale
//    · 仍按沙盒排版的播放族页面（GuideDemoScenes / GuideDemoMiniPlayer）：
//      width / height / safeAreaTop / homeIndicator / miniBarHeight / miniBarSideInset / s(_:)
//    · 外壳视觉：corner / swipeThreshold / introDuration
//  设置 / 同步 / 媒体库族已改真机 pt 画布，不再读沙盒常量。
//

import SwiftUI

/// 沙盒当前页面（与真实播放页的三个覆盖层一一对应）
enum DemoMode {
    case player
    case lyrics
    case search
    case karaoke
}

/// 200×434 沙盒的几何与缩放常量
enum DemoPhoneMetrics {
    static let width: CGFloat = 200
    static let height: CGFloat = 434

    /// 真机画布尺寸（iPhone 15 逻辑点）：演示内容按这个尺寸排版，再整体缩放
    static let canvasWidth: CGFloat = 393
    static let canvasHeight: CGFloat = 852
    /// 状态栏 / 灵动岛高度（真机 59）
    static let safeAreaTop: CGFloat = 59
    /// 底部 Home 指示条高度（真机 34）
    static let homeIndicator: CGFloat = 34
    /// 迷你播放条高度：封面 60 + 上下各 12
    static let miniBarHeight: CGFloat = 84
    /// 迷你播放条左右外边距（真机 12）
    static let miniBarSideInset: CGFloat = 12

    /// 真机画布 → 200×434 沙盒的比例（recon §8）
    static let canvasScale: CGFloat = width / canvasWidth

    /// 真实 App 的 pt → 沙盒 pt
    static func s(_ real: CGFloat) -> CGFloat { real * canvasScale }

    /// 沙盒（200×434）坐标 → 真机 pt（393×852）：x / y 各自除以 canvasScale。
    ///
    /// 口径（画布批 0 立）：**所有命中表一律用真机 pt 表达**；外壳手势入口
    /// （GuideDemoView / GuideDemoFlowView 拿到 value.startLocation 的地方）
    /// 统一在这里换算一次，之后一律按真机坐标判定，不再出现缩放后的 200 宽坐标。
    /// 本批只新增工具、不接线；后续批次迁移各段命中表时改用这里（见 §0.3 / §15 批 0）。
    static func canvasPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x / canvasScale, y: point.y / canvasScale)
    }

    /// 沙盒（200×434）矩形 → 真机 pt（393×852），口径同 canvasPoint，便于对照命中表。
    static func canvasRect(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX / canvasScale,
            y: rect.minY / canvasScale,
            width: rect.width / canvasScale,
            height: rect.height / canvasScale
        )
    }

    static let corner: CGFloat = DesignTokens.radius24
    static let swipeThreshold: CGFloat = 36
    /// 自动演示时长（秒）；分镜时间轴的四段划分见文件头
    static let introDuration: TimeInterval = 4.4
    /// 10pt（「试一下」提示）
    static let hintFont: CGFloat = DesignTokens.font12 * 0.833
}

// MARK: - 相位工具

/// 相位区间 → 0...1 线性进度（区间外夹紧）
func ramp(_ phase: Double, _ from: Double, _ to: Double) -> Double {
    guard to > from else { return 0 }
    return min(1, max(0, (phase - from) / (to - from)))
}

/// smoothstep：让分镜起落不那么机械
func ease(_ t: Double) -> Double {
    t * t * (3 - 2 * t)
}

/// 五阶缓出：起步快、收尾慢（封面滑出 / 全屏歌词推开用）
func outQuint(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    return 1 - pow(1 - x, 5)
}

/// back 缓出：末段轻微过冲（跟唱控制条升起用）
func backOut(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    let c = 1.70158
    let y = x - 1
    return 1 + (c + 1) * y * y * y + c * y * y
}
