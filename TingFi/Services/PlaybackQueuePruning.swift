//
//  PlaybackQueuePruning.swift
//  TingFi
//
//  删歌后的**播放队列联动**唯一入口（2026-12-08 批 4，审计 PL01）。
//
//  背景：删除曲目有两个入口——Mac 右键/曲库批量删（`TrackDeletionService.trash`）与
//  iOS 视图层 `TrackDeletionService.delete`。Mac 在删除后自己做了队列联动（原
//  `MacTrackContextMenu.handleDeletedTracksInPlayback`），iOS 只有播放页删除按钮自己切歌，
//  其余 9 个删除调用点都不碰队列 → **删掉正在播的歌，文件没了仍在播**。
//
//  收口方式（AGENTS.md 2026-09-15「共享语义唯一入口」）：决策与执行都只在本文件——
//    · `PlaybackQueueDecision.decide`：纯函数（无 UI / 无单例），队列 + 当前曲 + 被删集合 → 决定；
//    · `PlaybackQueuePruner.apply`：@MainActor 执行器，把决定落到 `PlayerEngine` 公开 API 上。
//  规则与 Mac 原实现**逐行等价**（挪逻辑不换行为，见 `TingFiTests/PlaybackQueuePruningTests.swift`）：
//    当前曲被删 → 队列还有存活曲目则续播「原下标位置的存活曲目」（越界取模回队首），否则停止清空；
//    当前曲未被删、队列只是变短 → 替换队列并修正 index；无变化 → 什么都不做。
//
//  target: 两端共享（iOS + TingFiMac；Mac 白名单见 project.pbxproj）。
//

import Foundation

/// 删除曲目之后播放队列该做什么（纯决策，结果可比较、可单测）。
enum PlaybackQueueDecision: Equatable {
    /// 队列与当前曲都不受影响。
    case none
    /// 当前曲未删，仅移除队列里的被删曲目（`PlayerEngine.normalizeIndexAndTrack` 修正 index）。
    case replaceQueue([Track])
    /// 当前曲被删但队列还有存活曲目：续播 `next`，队列替换为 `remaining`。
    case advance(next: Track, remaining: [Track])
    /// 当前曲被删且队列已无存活曲目：停止并清空当前曲目。
    case stopAndClear

    /// 决策（与 Mac `MacTrackContextMenu.handleDeletedTracksInPlayback` 抽出前逐行等价）。
    ///
    /// - Parameters:
    ///   - queue: 当前播放队列（`PlayerEngine.playbackQueue`）
    ///   - current: 当前曲目（`PlayerEngine.currentTrack`）
    ///   - deleted: 本次删除**请求**的 stableId 集合（与 Mac 原实现同口径）
    static func decide(queue: [Track], current: Track?, deleted: Set<String>) -> PlaybackQueueDecision {
        guard !deleted.isEmpty else { return .none }

        let remaining = queue.filter { !deleted.contains($0.stableId) }
        let currentWasDeleted = current.map { deleted.contains($0.stableId) } ?? false

        if currentWasDeleted {
            if remaining.isEmpty {
                return .stopAndClear
            }
            // 原队列中第一个被删曲目的下标 → remaining 里同位置的项 = 其后第一个存活曲目
            // （下标越界循环到队首）。rem 保持原相对顺序，前面的删项只会让下标前移。
            let deletedIndex = queue.firstIndex { deleted.contains($0.stableId) } ?? 0
            let next = remaining[deletedIndex % remaining.count]
            return .advance(next: next, remaining: remaining)
        }
        if remaining.count != queue.count {
            return .replaceQueue(remaining)
        }
        return .none
    }
}

/// 决策的执行器（唯一入口）：把 `PlaybackQueueDecision` 落到 `PlayerEngine` 的公开 API 上，
/// 不绕引擎内部状态。两端删除路径（Mac 右键/曲库批量、iOS 列表/批量/播放页）都走这里。
@MainActor
enum PlaybackQueuePruner {
    /// 生产入口：按当前引擎状态决策并执行（决策与执行同一 actor，读到的状态即执行的状态）。
    static func applyDeleted(_ deleted: Set<String>, to player: PlayerEngine) async {
        let decision = PlaybackQueueDecision.decide(
            queue: player.playbackQueue,
            current: player.currentTrack,
            deleted: deleted
        )
        await apply(decision, deleted: deleted, to: player)
    }

    /// 执行已算好的决策（`deleted` 用于同步修剪 `originalQueue`）。
    static func apply(
        _ decision: PlaybackQueueDecision,
        deleted: Set<String>,
        to player: PlayerEngine
    ) async {
        switch decision {
        case .none:
            return
        case .stopAndClear:
            // 没有可续播的曲目：停止并清空当前曲目（与 Mac 原实现同序）。
            player.playbackQueue = []
            player.pause()
            player.currentTrack = nil
        case let .advance(next, remaining):
            player.playbackQueue = remaining
            player.originalQueue.removeAll { deleted.contains($0) }
            if player.isPlaying {
                // 正在播放被删曲目 → 自动续播下一首（对齐 web）
                await player.playTrack(next, queue: remaining)
            } else {
                // 暂停/停止状态删当前曲 → 清引用不自动播
                player.pause()
                player.currentTrack = nil
            }
        case let .replaceQueue(remaining):
            // 只删了队列里的后续曲目：替换队列并修正 index
            player.playbackQueue = remaining
            player.originalQueue.removeAll { deleted.contains($0) }
            player.normalizeIndexAndTrack()
        }
    }
}
