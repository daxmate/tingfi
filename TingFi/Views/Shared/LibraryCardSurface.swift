//
//  LibraryCardSurface.swift
//  TingFi
//
// target: ios-only（引用 ios-only 的 LibraryHomeLayout；媒体库首页与曲库子页共用卡片表面）
//
//  媒体库行卡片表面唯一实现：首页分区行、所有歌曲列表行、艺术家列表行全部走
//  `.libraryCardSurface()`，禁止各页再手写背景 / 圆角 / 阴影。
//  几何常量 `LibraryCardMetrics` 与首页 `LibraryHomeLayout` 同源（改一处两边一起变）。
//

import SwiftUI

/// 曲库行卡片几何（唯一事实源；首页与子页共用）
enum LibraryCardMetrics {
    /// 卡片外左右边距（= 首页内容左右边距 16）
    static let outerHorizontalMargin = LibraryHomeLayout.contentPadding
    /// 卡片上下间距合计（= 首页分区行间距 16）
    static let rowSpacing = LibraryHomeLayout.rowSpacing
    /// 卡片内左右内边距（20）
    static let innerHorizontalPadding = DesignTokens.space20
    /// 卡片内上下内边距（16）
    static let innerVerticalPadding = DesignTokens.space16
}

/// 曲库行卡片表面：ultraThinMaterial 0.8 + radius12 + accent 阴影（唯一实现）
struct LibraryCardSurface: ViewModifier {
    @Environment(\.appAccentColor) private var accentColor

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(.ultraThinMaterial)
                    .opacity(0.8)
            )
            .cornerRadius(DesignTokens.radius12)
            .shadow(color: accentColor.opacity(0.15), radius: 4, x: 0, y: 2)
    }
}

extension View {
    /// 曲库行卡片表面统一入口
    func libraryCardSurface() -> some View {
        modifier(LibraryCardSurface())
    }
}
