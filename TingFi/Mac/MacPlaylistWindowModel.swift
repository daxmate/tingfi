//
//  MacPlaylistWindowModel.swift
//  TingFi
//
//  macOS 歌单独立窗口（T9）的读模型：
//    读 = LibraryReads（视图层唯一只读入口）；
//    写 = AppCoordinator 既有歌单写入口（唯一 post 点），本文件不自己发通知；
//    判断 = MacPlaylistWindowRules（纯逻辑，TingFiMacTests 直测）。
//
//  窗口绑定的是歌单 slug（跨窗稳定），不是 @State 传对象；slug 找不到 = missing 态。
//

import Foundation

/// 窗口里的一行：歌单项位置 + 曲目（position 只用于行 identity，随快照重建）。
struct MacPlaylistWindowEntry: Identifiable {
    let position: Int
    let track: Track
    let artistName: String?

    var id: String {
        "\(position)-\(track.stableId)"
    }
}

@MainActor
@Observable
final class MacPlaylistWindowModel {
    let slug: String

    private(set) var playlistId: Int64?
    private(set) var title = ""
    private(set) var entries: [MacPlaylistWindowEntry] = []
    /// 可移动目标歌单（不含自己）
    private(set) var targets: [Playlist] = []
    private(set) var state: MacPlaylistWindowDisplayState = .loading
    /// 歌单里有孤儿条目（曲目已不在库）时禁用拖拽：显示行数与库内行数不一致，
    /// 写回下标会错位 → 宁可只读（启动维护会清孤儿）。
    private(set) var isReorderable = true

    init(slug: String) {
        self.slug = slug
    }

    // MARK: - 读

    /// 重读歌单元数据 + 曲目。showingSpinner = true 只用于首次出现。
    func load(showingSpinner: Bool = false) {
        if showingSpinner {
            state = .loading
        }

        let playlists: [Playlist]
        do {
            playlists = try LibraryReads.playlists()
        } catch {
            AppLog.error(.ui, "❌ MacPlaylistWindow load playlists failed: \(error)")
            return
        }

        guard let index = MacPlaylistWindowRules.resolvedPlaylistIndex(
            slugs: playlists.map(\.slug),
            slug: slug
        ) else {
            state = .missing
            playlistId = nil
            entries = []
            targets = []
            return
        }

        let playlist = playlists[index]
        playlistId = playlist.id
        title = playlist.title
        targets = playlists.filter { $0.slug != playlist.slug }
        loadEntries(for: playlist)
    }

    private func loadEntries(for playlist: Playlist) {
        guard let id = playlist.id else {
            state = .missing
            entries = []
            return
        }
        do {
            let items = try LibraryReads.playlistItems(playlistId: id)
            let uniqueIds = Array(Set(items.map(\.trackStableId)))
            let tracks = try LibraryReads.tracksPreservingOrder(stableIds: uniqueIds)
            let tracksById = Dictionary(tracks.map { ($0.stableId, $0) }, uniquingKeysWith: { first, _ in first })
            // 艺人名一次批量取（禁止在 body 里逐行查库）
            let fallbackArtists = Dictionary(
                tracks.compactMap { track in track.artistId.map { (track.stableId, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
            let artistNames = (try? LibraryReads.artistDisplayNames(
                forTrackStableIds: tracks.map(\.stableId),
                fallbackArtistIdsByStableId: fallbackArtists
            )) ?? [:]
            entries = items.enumerated().compactMap { index, item in
                guard let track = tracksById[item.trackStableId] else { return nil }
                return MacPlaylistWindowEntry(
                    position: index,
                    track: track,
                    artistName: artistNames[track.stableId]
                )
            }
            isReorderable = entries.count == items.count
            state = .ready
        } catch {
            AppLog.error(.ui, "❌ MacPlaylistWindow load tracks failed: \(error)")
            entries = []
            isReorderable = false
            state = .ready
        }
    }

    // MARK: - 写（只调用既有歌单写入口；刷新由 .playlistsChanged 订阅统一做）

    /// 拖拽重排：本地先生效 → 单步序列写回 → 通知到达后各窗口统一重读。
    func moveEntries(fromOffsets: IndexSet, toOffset: Int, using coordinator: AppCoordinator) {
        guard let playlistId, state == .ready, isReorderable else { return }
        let count = entries.count
        let order = MacPlaylistWindowRules.movedOrder(count: count, fromOffsets: fromOffsets, toOffset: toOffset)
        let plan = MacPlaylistWindowRules.moves(count: count, fromOffsets: fromOffsets, toOffset: toOffset)
        guard !plan.isEmpty else { return }

        let reordered = order.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        guard reordered.count == count else { return }
        entries = reordered

        do {
            try coordinator.performPlaylistMutationBatch {
                for move in plan {
                    try coordinator.reorderPlaylistItems(
                        playlistId: playlistId,
                        from: move.from,
                        to: move.to
                    )
                }
            }
        } catch {
            AppLog.error(.ui, "❌ MacPlaylistWindow reorder failed: \(error)")
            load()
        }
    }

    /// 批量从歌单移除（不删曲库文件）。
    func removeEntries(ids: Set<String>, using coordinator: AppCoordinator) {
        guard let playlistId else { return }
        let selected = entries.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        do {
            try coordinator.performPlaylistMutationBatch {
                for entry in selected {
                    try coordinator.removeFromPlaylist(
                        playlistId: playlistId,
                        trackStableId: entry.track.stableId
                    )
                }
            }
        } catch {
            AppLog.error(.ui, "❌ MacPlaylistWindow remove failed: \(error)")
            load()
        }
    }

    /// 批量移动到另一歌单：先加入目标（保留源顺序），再从源移除；整批一次广播。
    func moveEntries(ids: Set<String>, to target: Playlist, using coordinator: AppCoordinator) {
        guard let playlistId, let targetId = target.id, targetId != playlistId else { return }
        let offsets = IndexSet(
            entries.enumerated()
                .filter { ids.contains($0.element.id) }
                .map(\.offset)
        )
        guard !offsets.isEmpty else { return }
        let plan = MacPlaylistWindowRules.batchMove(
            source: entries.map(\.track.stableId),
            selectedOffsets: offsets,
            target: []
        )
        let movingIds = plan.target
        guard !movingIds.isEmpty else { return }
        do {
            try coordinator.performPlaylistMutationBatch {
                for stableId in movingIds {
                    try coordinator.addToPlaylist(playlistId: targetId, trackStableId: stableId)
                }
                for stableId in movingIds {
                    try coordinator.removeFromPlaylist(playlistId: playlistId, trackStableId: stableId)
                }
            }
        } catch {
            AppLog.error(.ui, "❌ MacPlaylistWindow move failed: \(error)")
            load()
        }
    }
}
