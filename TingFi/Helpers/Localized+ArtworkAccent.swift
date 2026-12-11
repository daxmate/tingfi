//
//  Localized+ArtworkAccent.swift
//  TingFi
//
//  强调色跟随封面（T11，2026-12-11）的文案入口。
//
//  单独成文件而不是继续堆进 LocalizationHelper.swift：那个文件已在结构预算的
//  600 行线上，新增键走独立扩展（同 Localized+SkipSilence.swift 的先例）。
//

import Foundation

extension Localized {
    /// 设置 → 外观：强调色跟随当前曲目封面主色（开关标题）。
    static var artworkAccentFollow: String { "artwork_accent_follow".localized }

    /// 同上：开关说明（取不到合适主色时回落手动色；点选颜色会回到手动模式）。
    static var artworkAccentFollowFootnote: String { "artwork_accent_follow_footnote".localized }
}
