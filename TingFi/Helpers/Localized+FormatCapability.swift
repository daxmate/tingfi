//
//  Localized+FormatCapability.swift
//  TingFi
//
//  格式能力（T6）与打开文件导入提示（T7）的文案入口。
//  单独成文件：LocalizationHelper.swift 已到结构预算上限。
//

import Foundation

extension Localized {
    // MARK: - 打开文件导入（T7）

    /// 「正在导入…」：双击/拖 Dock 打开未入库文件时的可见提示。
    static var openFileImporting: String { "open_file_importing".localized }

    // MARK: - 格式能力（T6）

    /// 设置页交叉淡化分区：列出不受支持的格式。
    static var crossfadeUnsupportedFormats: String { "crossfade_unsupported_formats".localized }
    static var formatLimitedCrossfade: String { "format_limited_crossfade".localized }
    static var formatLimitedGapless: String { "format_limited_gapless".localized }
    static var formatLimitedBoth: String { "format_limited_both".localized }
}
