//
//  MacPlayerMetrics.swift
//  TingFi
//  TingFiMac target only.
//
//  播放页右栏大封面的边长口径（2026-12-08 大屏留白修复）。
//
//  为什么需要：封面原先写死 240×240，全屏/大窗时播放区被拉到 900pt+ 仍不变，
//  右栏留白过大。这里把「详情区实测尺寸 → 封面边长」抽成纯函数，可单测。
//
//  输入口径（重要）：传的是**右栏详情区（MacPlayerView 整体）实测尺寸**，不是
//  播放区自身高度——播放区高度由封面等内容的固有高度反推，用播放区尺寸算封面
//  会形成「封面变大 → 播放区变高 → 封面再变大」的布局反馈环。详情区尺寸由外层
//  容器决定，与封面大小无关，因此不会成环。
//
//  上限 360 的依据：ArtworkCache.maxFullArtworkPixelSize = 768，2x 屏上约 720px
//  的图放到 360pt 仍不糊；再放大就得请求更大的图，收益不抵内存。
//
//  8pt 量化的依据：拖动窗口时尺寸连续变化，逐像素重排会让封面「抖动」；
//  量化到 8 的倍数既保持视觉平滑，又避免高频失效重绘。向下取整保证结果 ≤ 360。
//

import CoreGraphics

/// 播放页封面边长口径（纯函数，无 UI 依赖）。
enum MacPlayerMetrics {
    /// 封面边长下限（小窗/默认窗仍保持原 240）
    static let artworkMinSide: CGFloat = 240
    /// 封面边长上限（大屏封顶，不随窗口无限放大）
    static let artworkMaxSide: CGFloat = 360
    /// 宽度占比：详情区宽 × 0.36
    static let artworkWidthRatio: CGFloat = 0.36
    /// 高度占比：详情区高 × 0.50
    static let artworkHeightRatio: CGFloat = 0.50
    /// 尺寸量化步长（8pt）
    static let artworkQuantize: CGFloat = 8

    /// 详情区实测尺寸 → 封面边长。
    /// - Parameters:
    ///   - containerWidth: 右栏详情区宽度（不是播放区宽度）。
    ///   - containerHeight: 右栏详情区高度（不是播放区高度）。
    /// - Returns: 边长 ∈ [240, 360]，且为 8 的倍数；非法输入回落到 240。
    static func artworkSide(containerWidth: CGFloat, containerHeight: CGFloat) -> CGFloat {
        guard containerWidth.isFinite, containerHeight.isFinite,
              containerWidth > 0, containerHeight > 0 else {
            return artworkMinSide
        }
        let raw = min(containerWidth * artworkWidthRatio, containerHeight * artworkHeightRatio)
        guard raw.isFinite else { return artworkMinSide }
        let clamped = min(max(raw, artworkMinSide), artworkMaxSide)
        let quantized = (clamped / artworkQuantize).rounded(.down) * artworkQuantize
        return min(max(quantized, artworkMinSide), artworkMaxSide)
    }

    // MARK: - 播放页内容宽度（2026-12-09 三排对齐）

    /// 播放页三排（进度条 / 播放键 / 工具栏）的统一内容宽度上限。
    ///
    /// 为什么是 420：沿用进度条原先的 `.frame(maxWidth: 420)` 口径——那是三排里
    /// 唯一被用户认可的宽度。其余两排改用同一事实源后左右边缘才能严格对齐；
    /// 视图层禁止再写裸 420。
    static let contentWidth: CGFloat = 420

    /// 播放区左右内边距合计（playerSection 的 `.padding(.horizontal, space32)` × 2）。
    /// 本文件只依赖 CoreGraphics（不引 DesignTokens），故以字面量 + 不变量记录。
    static let contentHorizontalInsets: CGFloat = 64

    /// 内容宽度下限。240 的依据：五个 16pt 图标 + 最小音量滑杆（44pt）+ 项间距
    /// 在该宽度内仍排得下；再窄时 `.frame(maxWidth:)` 按实际提案自然收缩，不会横向裁切。
    static let contentWidthMinimum: CGFloat = 240

    /// 右栏实测宽度 → 三排统一内容宽度。
    ///
    /// - Parameter availableWidth: 播放区（含内边距）的实测宽度；非法/未测量时回落到上限。
    /// - Returns: `min(420, max(240, availableWidth - 64))`；非有限输入回落 420。
    static func contentWidth(availableWidth: CGFloat) -> CGFloat {
        guard availableWidth.isFinite, availableWidth > 0 else { return Self.contentWidth }
        let inner = availableWidth - contentHorizontalInsets
        guard inner.isFinite else { return Self.contentWidth }
        return min(Self.contentWidth, max(contentWidthMinimum, inner))
    }
}
