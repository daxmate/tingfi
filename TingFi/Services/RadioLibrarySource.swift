//
//  RadioLibrarySource.swift
//  TingFi
//
//  T13 种子电台：曲库快照的数据源适配（唯一 I/O 点）。
//
//  复用现有推荐数据源 RecommendationDataSource.loadInput：
//  一次读取 track / artist / album / play_history / favorite / playlist_item，
//  电台不再自己写一套 DB 查询，也不另建表。
//
//  最近播放口径 = RecommendationBatchPolicy.recentBlacklistWindow（7 天），
//  与会话内去重是两层独立约束：前者排除「最近听过」，后者排除「本会话发过」。
//  黑名单口径 = RecommendationBlacklist（曲目键 + 艺人键），与推荐页「不再推荐」同源。
//

import Foundation

/// 生产曲库快照来源（纯适配，不含排序 / 出队逻辑）。
struct RecommendationRadioLibrarySource: RadioLibraryLoading {
    /// 最近播放排除窗口（复用推荐批策略的 7 天窗口）。
    var recentWindow: TimeInterval = RecommendationBatchPolicy.recentBlacklistWindow

    func load() async -> RadioLibrarySnapshot? {
        let blacklist = RecommendationBlacklistStore.load(from: RecommendationBlacklistStore.defaultURL())
        guard let input = await RecommendationDataSource.loadInput(blacklist: blacklist) else { return nil }
        return Self.makeSnapshot(from: input, recentWindow: recentWindow)
    }

    /// 画像输入 → 电台快照（纯映射，可单测）。
    static func makeSnapshot(
        from input: RecommendationProfileInput,
        recentWindow: TimeInterval
    ) -> RadioLibrarySnapshot {
        let cutoff = input.now.addingTimeInterval(-recentWindow)
        let recentlyPlayed = Set(
            input.plays
                .filter { $0.playedAt >= cutoff }
                .map(\.trackStableId)
        )
        let maxPlays = input.tracks.map(\.playCount).max() ?? 0
        let maxLog = log1p(Double(max(0, maxPlays)))

        let tracks = input.tracks.map { info -> RadioTrack in
            let artistKey = RecommendationLibraryMatcher.artistKey(info.artist)
            let popularityDenominator = maxLog > 0 ? maxLog : 1
            let plays = min(1, log1p(Double(max(0, info.playCount))) / popularityDenominator)
            let popularity = min(1, plays * 0.9 + (info.isFavorite ? 0.1 : 0))
            return RadioTrack(
                stableId: info.stableId,
                // 无艺人：用 stableId 当伪艺人键，避免所有「无艺人曲目」被当成同一艺人。
                artistKey: artistKey.isEmpty ? "sid:" + info.stableId : artistKey,
                genreKey: normalizedGenre(info.genre),
                popularity: popularity,
                isRecentlyPlayed: recentlyPlayed.contains(info.stableId),
                isBlacklisted: input.blacklist.contains(title: info.title, artist: info.artist)
            )
        }
        return RadioLibrarySnapshot(tracks: tracks)
    }

    private static func normalizedGenre(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }
}
