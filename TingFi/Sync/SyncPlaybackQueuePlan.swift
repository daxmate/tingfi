//
//  SyncPlaybackQueuePlan.swift
//  TingFi
//
//  playTrack 附带队列的纯决策（iPhone 发送 / Mac 解析共用）。
//  只依赖 Foundation：TingFiMacTests 之外的双端测试与执行侧共用同一入口。
//

import Foundation

enum SyncPlaybackQueuePlan {
    /// 一次点播最多携带的队列条数（状态窗口上限与搜索上限取小者）。
    static var maxItems: Int { min(SyncPlaybackLimits.maxQueueItems, SyncPlaybackLimits.maxSearchLimit) }

    /// 清洗对端 / 搜索传来的 ID：去空白、去空串、按首次出现去重、截断到上限。
    static func sanitized(_ stableIDs: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in stableIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            result.append(id)
            if result.count >= maxItems { break }
        }
        return result
    }

    /// Mac 执行侧解析顺序：保持入参顺序；主曲不在队列里时放到队首。
    static func resolvedIDs(mainStableID: String, requested: [String]) -> [String] {
        let ids = sanitized(requested)
        if ids.contains(mainStableID) { return ids }
        return [mainStableID] + ids
    }

    /// iPhone 发送侧：空 / 单条回退单曲行为（发空队列）；多条时确保包含主曲。
    static func commandQueue(mainStableID: String, requested: [String]) -> [String] {
        let ids = sanitized(requested)
        guard ids.count > 1 else { return [] }
        return ids.contains(mainStableID) ? ids : [mainStableID] + ids
    }
}
