//
//  GuideSearch.swift
//  TingFi
//
// target: ios-only（仅 FeatureGuideView 消费；Mac 帮助页为 MacSettings 目录）
//
//  帮助中心（FeatureGuideView）搜索匹配的**唯一实现**：
//  - 归一：去首尾空白 + 大小写 / 变音符号 / 全半角折叠（query 与命中文本同口径）
//  - 空查询 = 全部命中（视图据此显示完整目录）
//  - 命中 = 标题或详情包含 query 子串
//  视图层只调用 GuideSearch.matches，不自行实现第二套匹配规则。
//

import Foundation

enum GuideSearch {
    /// 归一文本（query 与 haystack 共用同一口径，避免两边大小写规则漂移）
    static func normalized(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: nil
            )
    }

    /// 空查询 → true（不过滤）；否则标题或详情命中即 true。
    static func matches(query: String, title: String, detail: String) -> Bool {
        let needle = normalized(query)
        guard !needle.isEmpty else { return true }
        return normalized(title).contains(needle) || normalized(detail).contains(needle)
    }
}
