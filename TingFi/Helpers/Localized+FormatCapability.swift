//
//  Localized+FormatCapability.swift
//  TingFi
//
//  打开文件导入提示（T7）的文案入口。
//  单独成文件：LocalizationHelper.swift 已到结构预算上限。
//

import Foundation

extension Localized {
    // MARK: - 打开文件导入（T7）

    /// 「正在导入…」：双击/拖 Dock 打开未入库文件时的可见提示。
    static var openFileImporting: String { "open_file_importing".localized }
}
