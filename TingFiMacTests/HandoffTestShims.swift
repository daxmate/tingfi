//
//  HandoffTestShims.swift
//  TingFiMacTests
//
//  TingFiMacTests 是「白名单编译」target：只编需要的纯逻辑源码，不链接 App target。
//  RecommendationNormalization 的默认折叠实现引用了 RecommendationKey（定义在
//  RecommendationTypes.swift，连带画像/网络类型，太重）。本文件的 RecommendationKey
//  只用于让编译闭环；测试统一走 RecommendationScriptFolding.setInjection 注入折叠，
//  不会执行到这里。生产实现见 TingFi/Services/RecommendationTypes.swift。
//

import Foundation

enum RecommendationKey {
    static func normalizeTitle(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func primaryArtist(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
