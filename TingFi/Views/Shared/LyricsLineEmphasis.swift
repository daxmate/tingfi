//
//  LyricsLineEmphasis.swift
//  TingFi
//
//  歌词行「强调级别」的**纯函数**（iOS `LyricsView` 唯一实现）：
//  距离分级的前景色（角色 + 透明度）与整行透明度。
//
//  背景（2026-12-06）：原本是 `Views/Player/LyricsView+LyricsContent.swift` 里两条
//  各写一遍的 if 阈值链（lineColor 320-340 / lineOpacity 341-356），抽出来后只保留数值表，
//  视图只做「算出来 → 用」。**数值原样搬，一个都不许调**——这是两端歌词明暗一致性的锚点。
//
//  依赖方向：本文件是叶子（只 import Foundation），不读单例：`karaokeOn` 由调用方传入
//  （原实现直接读 `KaraokeController.isKaraokeOn`，纯函数化后测试可覆盖）。
//
// target: ios-only
//

import Foundation

enum LyricsLineEmphasis {
    /// 前景色角色：`.accent` = 主题强调色（当前句），`.primary` = 正文色（按 `opacity` 淡出）。
    enum Role: Equatable {
        case accent
        case primary
    }

    /// 一行的强调级别。
    struct Style: Equatable {
        /// 前景色角色
        let role: Role
        /// 前景色透明度（只对 `.primary` 生效；`.accent` 恒为不透明）
        let opacity: Double
        /// 整行视图透明度
        let rowOpacity: Double
    }

    /// 距离分级：`distance` = 与当前句的行距（无当前句时调用方传 99）。
    static func evaluate(
        distance: Int,
        isActive: Bool,
        isReading: Bool,
        karaokeOn: Bool
    ) -> Style {
        if karaokeOn {
            // 跟唱：当前句主题色，其余正常可见
            return isActive
                ? Style(role: .accent, opacity: 1.0, rowOpacity: 1.0)
                : Style(role: .primary, opacity: 0.8, rowOpacity: 0.8)
        }
        if isReading {
            // 阅读态：全亮、不分级（当前行 accent + 加粗高亮，其余 primary）
            return isActive
                ? Style(role: .accent, opacity: 1.0, rowOpacity: 1.0)
                : Style(role: .primary, opacity: 1.0, rowOpacity: 1.0)
        }
        if isActive {
            return Style(role: .accent, opacity: 1.0, rowOpacity: 1.0)
        }
        if distance <= 1 {
            return Style(role: .primary, opacity: 0.75, rowOpacity: 0.9)
        }
        if distance <= 2 {
            return Style(role: .primary, opacity: 0.4, rowOpacity: 0.6)
        }
        if distance <= 3 {
            return Style(role: .primary, opacity: 0.18, rowOpacity: 0.3)
        }
        return Style(role: .primary, opacity: 0.18, rowOpacity: 0.15)
    }
}
