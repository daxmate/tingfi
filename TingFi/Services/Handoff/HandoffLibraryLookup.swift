//
//  HandoffLibraryLookup.swift
//  TingFi
//
//  iPhone ↔ Mac 接力播放（T12）· 生产曲库查询接线（HandoffResolver 的 IO 侧）。
//
//  - stableId：LibraryReads.track（只读查询唯一入口）
//  - contentHash：全量曲目里按 content_hash 过滤（库通常已在导入时指纹）
//  - 标题/艺人：全量候选 + 批量艺人名；归一化/匹配由 HandoffResolver 负责，
//    本文件不实现第二套归一化。
//
//  ⚠️ 只在收到接力时执行（低频）；不做缓存，避免和曲库扫描抢内存。
//

import Foundation

enum HandoffLibraryLookup {
    static func makeResolver() -> HandoffResolver {
        HandoffResolver(
            byStableId: { stableId in
                guard let track = try? LibraryReads.track(stableId: stableId) else { return nil }
                return HandoffCandidate(track: track, artistName: artistNames(for: [track])[track.stableId] ?? "")
            },
            byContentHash: { hash in
                guard let tracks = try? LibraryReads.allTracks() else { return [] }
                let hits = tracks.filter { $0.contentHash == hash }
                return candidates(from: hits)
            },
            byTitleArtist: { _, _ in
                guard let tracks = try? LibraryReads.allTracks() else { return [] }
                return candidates(from: tracks)
            }
        )
    }

    private static func candidates(from tracks: [Track]) -> [HandoffCandidate] {
        guard !tracks.isEmpty else { return [] }
        let names = artistNames(for: tracks)
        return tracks.map { HandoffCandidate(track: $0, artistName: names[$0.stableId] ?? "") }
    }

    private static func artistNames(for tracks: [Track]) -> [String: String] {
        let ids = tracks.map(\.stableId)
        return (try? LibraryReads.artistDisplayNames(forTrackStableIds: ids)) ?? [:]
    }
}
