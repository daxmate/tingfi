//
//  WidgetPresentation.swift
//  PlayerWidget
//
//  iOS / macOS 两个小组件 target 共用的展示原语（T8）：
//    · WidgetTheme —— 强调色 hex 解析（沿用 iOS 既有实现，逐字搬移）
//    · WidgetTimeText —— 静态 m:ss 渲染（小组件不逐秒 tick）
//
//  纯 SwiftUI，不碰 UIKit/AppKit，因此同一份源码可以直接进 TingFiMacWidget。
//

import SwiftUI

// MARK: - Theme

/// Same hex parsing as the medium layout (which keeps its fileprivate
/// Color(hex:)); scoped by name so the files do not redeclare it.
enum WidgetTheme {
    static func color(hex: String) -> Color {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default: (a, r, g, b) = (255, 0, 0, 0)
        }
        return Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }

    /// Widget 的默认强调色（无封面色时的 iOS 既有兜底值）。
    static let defaultHex = "FF6B9D"
}

// MARK: - Time

/// Static m:ss / h:mm:ss rendering — the widget never ticks per second.
enum WidgetTimeText {
    static func text(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
