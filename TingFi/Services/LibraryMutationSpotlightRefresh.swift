//
//  LibraryMutationSpotlightRefresh.swift
//  TingFi
//
//  删除 / 改名后让 Spotlight 里的 AppEntity 索引失效（L03，2026-12-08 UI 刷新批 6）。
//
//  现状（读码结论）：`SpotlightLibraryIndexer.activate()` 只在「曲库索引完成」时排一次
//  去抖重建 —— 删除 / 改名不触发任何曲库重扫，索引会一直留着旧条目（已删的歌仍可搜到，
//  改名的歌单还是旧名字）。这里补一个显式的失效钩子。
//
//  为什么是全量重建而不是 `deleteSearchableItems(identifiers:)`：实体在索引里的
//  uniqueIdentifier 由 AppIntents 生成（含类型域），本机无法核实 Song 的 stableId 与
//  Playlist / Album 的数字 id 是否与他类撞车 —— 猜错会误删别类条目。全量重建走已验证的
//  路径（`deleteAllSearchableItems` → 按类型 `indexAppEntities`），只作用于本 App 的
//  命名索引 `QQPlayerLibrary`，语义确定；删除 / 改名低频，2s 去抖会把批量删除合并成一次。
//

import Foundation

enum LibraryMutationSpotlightRefresh {
    /// 曲库条目被删除 / 改名后调用（主线程；索引器本身是 @MainActor）。
    @MainActor
    static func scheduleReindex() {
        // os(iOS) 必须有：MediaIntents 在 macOS SDK 也能 import，但索引器本身只编进 iOS target。
        #if os(iOS) && canImport(MediaIntents)
            if #available(iOS 27.0, *) {
                SpotlightLibraryIndexer.shared.scheduleReindex(after: 2)
            }
        #endif
    }
}
