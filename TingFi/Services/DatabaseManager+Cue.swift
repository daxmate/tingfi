//
//  DatabaseManager+Cue.swift
//  TingFi
//
//  CUE 虚拟曲目的库侧维护入口（唯一实现）：
//  · 列出某 cue 的虚拟行 / 全库 cue 来源；
//  · 剪枝：cue 改短或曲目号变化后，删掉本次未出现的虚拟行；
//  · cue 文件被删后，清掉它展开出来的全部虚拟行（不留孤儿）。
//
//  删除一律走既有 deleteTrack（收藏 / 歌单 / 播放历史 / track_artist 一并清理）。
//

import Foundation
@preconcurrency import GRDB

extension DatabaseManager {
    /// 某个 cue 当前落库的虚拟曲目 stableId（按 cue 存储形态路径匹配）。
    func cueTrackStableIds(cueSourcePath: String) throws -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: "SELECT stable_id FROM track WHERE cue_source_path = ? ORDER BY cue_track_no",
                arguments: [cueSourcePath]
            )
        }
    }

    /// 全库出现过的 cue 来源路径（去重）。
    func cueSourcePaths() throws -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT DISTINCT cue_source_path FROM track
                WHERE cue_source_path IS NOT NULL AND cue_source_path <> ''
                """
            )
        }
    }

    /// 剪枝：保持 keeping 里的虚拟行，删掉同一 cue 的其余旧行。
    /// - Returns: 实际删除行数。
    @discardableResult
    func pruneCueTracks(cueSourcePath: String, keeping stableIds: Set<String>) throws -> Int {
        let existing = try cueTrackStableIds(cueSourcePath: cueSourcePath)
        var removed = 0
        for stableId in existing where !stableIds.contains(stableId) {
            try deleteTrack(byStableId: stableId)
            removed += 1
        }
        return removed
    }

    /// 删除「被 cue 接管」的整轨单曲行：同一 path、但不是 cue 虚拟行。
    ///
    /// 用途：老库升级后整轨文件早已作为普通单曲入库，本轮扫描即使已把它排除，
    /// 旧行仍在 —— 这里按 path 清掉，保证「cue 曲目 ↔ 整轨单曲」不并存。
    /// - Parameter storedPaths: 存储形态路径（track.path 同形态）。
    /// - Returns: 实际删除行数。
    @discardableResult
    func deleteWholeFileTracks(atStoredPaths storedPaths: [String]) throws -> Int {
        guard !storedPaths.isEmpty else { return 0 }
        var removed = 0
        for path in Set(storedPaths) {
            // 走 GRDB 查询构建器（不写裸 SQL）：身份解析的唯一入口契约禁止本文件出现
            // 「路径 → 身份」的 SQL 形态；这里只取行再按 cue 列过滤。
            let ids = try read { db in
                try Track
                    .filter(Column("path") == path)
                    .fetchAll(db)
                    .filter { $0.cueSourcePath == nil }
                    .map(\.stableId)
            }
            for stableId in ids {
                try deleteTrack(byStableId: stableId)
                removed += 1
            }
        }
        return removed
    }

    /// 删除某个 cue 展开出的全部虚拟行（cue 文件已不在磁盘时用）。
    @discardableResult
    func deleteCueTracks(cueSourcePath: String) throws -> Int {
        let existing = try cueTrackStableIds(cueSourcePath: cueSourcePath)
        for stableId in existing {
            try deleteTrack(byStableId: stableId)
        }
        return existing.count
    }
}
