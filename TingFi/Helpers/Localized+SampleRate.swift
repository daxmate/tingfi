//
//  Localized+SampleRate.swift
//  TingFi
//
//  输出采样率匹配（macOS 设置 → 播放）的文案入口。
//  单独成文件而不是继续堆进 LocalizationHelper.swift：那个文件已逼近结构预算上限，
//  新增键走独立扩展（与 Localized+SkipSilence.swift 同一惯例）。
//

import Foundation

extension Localized {
    static var sampleRateMatching: String { "sample_rate_matching".localized }
    static var sampleRateMatchingDescription: String { "sample_rate_matching_description".localized }
}
