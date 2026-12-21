//
//  MacEQGraphBackdrop.swift
//  TingFi
//  TingFiMac target only.
//
//  EQ 曲线图背景的唯一入口（2026-12-22）：玻璃生效时底板用 .ultraThinMaterial 材质卡片，
//  未生效时维持 controlBackgroundColor 逐像素不变。生效判据取既有环境值并集
//  （macSettingsGlassActive || macWindowGlassActive，与 MacSheetGlassListBackground 同口径）；
//  两个环境值已由 MacSettingsGlassScene / MacSheetGlass 算好注入，这里不另读开关 / 降低透明度。
//

import SwiftUI

/// EQ 曲线图背景的样式决定（纯逻辑，可由 TingFiMacTests 直编）。
enum MacEQGraphBackdrop: Equatable {
    /// 玻璃生效：毛玻璃材质卡片（圆角由曲线图自身的 RoundedRectangle 提供）
    case material
    /// 玻璃未生效：系统 controlBackgroundColor 原样
    case systemControlBackground

    /// 生效判据唯一实现：设置窗作用域或主窗作用域任一为真 → 材质；都假 → 系统色。
    static func resolve(settingsGlass: Bool, windowGlass: Bool) -> MacEQGraphBackdrop {
        settingsGlass || windowGlass ? .material : .systemControlBackground
    }

    /// 交给 `RoundedRectangle.fill(_:)` 使用的类型擦除样式。
    var shapeStyle: AnyShapeStyle {
        switch self {
        case .material:
            AnyShapeStyle(.ultraThinMaterial)
        case .systemControlBackground:
            AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
        }
    }
}
