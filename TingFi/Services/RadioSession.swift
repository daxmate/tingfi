//
//  RadioSession.swift
//  TingFi
//
//  T13 种子电台：队列策略（纯逻辑、无 IO、iOS + macOS 共享）。
//
//  口径（用户 2026-12-11 拍板）：「以这首歌开始电台」= 本地曲库 + 现有推荐数据源，
//  不引入声学特征、不接外部电台 API、不新增第二套推荐评分。
//
//  本文件只负责「下一首该放什么」的会话状态与出队规则：
//    · 会话状态（种子 / 已发放 / 艺人记录 / 模式 / 候选池游标）可 Codable 持久化；
//    · 出队硬约束：同艺人连续 ≤2（候选不足放宽到 3）、会话内绝不重复、
//      排除当前播放队列、排除最近播放 / 黑名单；
//    · 分批：首批 30、剩余 <5 时续 20、单会话上限 200；
//    · 随机源可注入（复用 RecommendationSeededRandom），同 seed → 同结果。
//
//  ⚠️ 排序权重是队列排序策略，不是推荐打分模型：输入只来自现有
//  RecommendationProfileInput 的事实（播放次数 / 收藏 / 风格 / 艺人），
//  不复制 RecommendationScorer / RecommendationRankerV3 的公式，也不改变它们的输出。
//

import Foundation

// MARK: - 模式

/// 电台模式：只影响后续批次的排序权重，已进入播放队列的曲目不动。
enum RadioMode: String, Codable, CaseIterable, Sendable {
    /// 标准：同艺人 / 同风格 / 热门 / 冷门 均衡。
    case standard
    /// 更多类似：提升同艺人、同风格权重。
    case moreLike
    /// 更多冷门：压低热门度权重、提高冷门（1 - 热门度）权重。
    case moreObscure
}

// MARK: - 输入

/// 电台种子（持久化用；展示信息从曲库现查，不重复存）。
struct RadioSeed: Codable, Equatable, Sendable {
    var trackStableId: String
    var artistKey: String
    var genreKey: String?
}

/// 曲库快照里的一首（已归一化；不含文件路径等展示字段）。
struct RadioTrack: Sendable, Equatable {
    var stableId: String
    var artistKey: String
    var genreKey: String?
    /// 0…1 的热门度（播放次数 / 收藏合成都由数据源算好）。
    var popularity: Double
    /// 最近播放窗口内（复用 PlayHistory 口径，默认 7 天）。
    var isRecentlyPlayed: Bool
    /// 推荐黑名单（曲目 / 艺人）命中。
    var isBlacklisted: Bool
}

/// 一次电台可用的曲库快照（由 RadioLibrarySource 从 RecommendationProfileInput 构建）。
struct RadioLibrarySnapshot: Sendable, Equatable {
    var tracks: [RadioTrack]

    func track(stableId: String) -> RadioTrack? {
        tracks.first { $0.stableId == stableId }
    }
}

// MARK: - 队列参数

/// 电台分批参数（唯一事实源；测试与 UI 都读这里，禁止散落字面量）。
enum RadioSessionPolicy {
    /// 首批总曲目数（含种子曲）。
    static let initialBatchSize = 30
    /// 续批条数。
    static let refillBatchSize = 20
    /// 播放队列里剩余未播曲目低于此值时续批。
    static let refillThreshold = 5
    /// 单会话最多发放曲目数（防无限）。
    static let maxSessionTracks = 200
    /// 候选池上限（持久化体积有界）。
    static let candidatePoolLimit = 240
    /// 同艺人连续上限。
    static let artistRunLimit = 2
    /// 候选不足时允许放宽到的连续上限（绝不放宽去重）。
    static let relaxedArtistRunLimit = 3
    /// 艺人记录保留的最近发放条数（诊断 / 连续判定用）。
    static let recentArtistWindow = 30
    /// 排序抖动幅度（同分打破平局；同 seed 可复现）。
    static let scoreJitter = 0.04
}

// MARK: - 排序权重（队列策略，不是推荐评分）

/// 四信号权重：同艺人 / 同风格 / 热门度 / 冷门度。
struct RadioOrderingWeights: Equatable, Sendable {
    var sameArtist: Double
    var sameGenre: Double
    var popularity: Double
    var obscurity: Double

    /// 模式 → 权重（和为 1；只影响未发放候选的顺序）。
    static func forMode(_ mode: RadioMode) -> RadioOrderingWeights {
        switch mode {
        case .standard:
            return RadioOrderingWeights(sameArtist: 0.40, sameGenre: 0.30, popularity: 0.20, obscurity: 0.10)
        case .moreLike:
            return RadioOrderingWeights(sameArtist: 0.55, sameGenre: 0.35, popularity: 0.05, obscurity: 0.05)
        case .moreObscure:
            return RadioOrderingWeights(sameArtist: 0.20, sameGenre: 0.30, popularity: 0.05, obscurity: 0.45)
        }
    }
}

// MARK: - 候选池条目

/// 候选池只存「出队判定需要的字段」，不持久化整首曲目。
struct RadioPoolEntry: Codable, Equatable, Sendable {
    var stableId: String
    var artistKey: String
}

// MARK: - 会话

/// 电台会话（值类型；控制器持有并持久化）。
struct RadioSession: Codable, Equatable, Sendable {
    /// 会话结构版本（未来字段变化时用于干净退出，而不是崩）。
    static let schemaVersion = 1

    var version: Int = RadioSession.schemaVersion
    var seed: RadioSeed
    var mode: RadioMode
    /// 会话内已发放的全部曲目（按发放顺序；「最近 30 首」是它的尾部窗口）。
    var issuedTrackIds: [String]
    /// 已发放曲目的艺人键尾部窗口（连续判定用）。
    var issuedArtistKeys: [String]
    /// 未发放候选（按当前模式的权重排好序）。
    var candidatePool: [RadioPoolEntry]
    /// 候选池游标（指向下一个待检查条目）。
    var cursor: Int
    /// 已发放总数（与 issuedTrackIds.count 同源，单独存便于上限判定）。
    var totalIssued: Int
    /// 本次会话的随机种子（同 seed 同结果）。
    var randomSeed: UInt64

    /// 快速成员判定。
    var issuedSet: Set<String> { Set(issuedTrackIds) }

    /// 是否已到单会话上限。
    var isExhausted: Bool { totalIssued >= RadioSessionPolicy.maxSessionTracks }

    // MARK: 构造

    /// 以种子曲创建会话：种子立即记为「已发放」，首批只需再取 initialBatchSize - 1 首。
    static func make(
        seedStableId: String,
        library: RadioLibrarySnapshot,
        mode: RadioMode = .standard,
        randomSeed: UInt64
    ) -> RadioSession? {
        guard let seedTrack = library.track(stableId: seedStableId) else { return nil }
        let seed = RadioSeed(
            trackStableId: seedStableId,
            artistKey: seedTrack.artistKey,
            genreKey: seedTrack.genreKey
        )
        var session = RadioSession(
            seed: seed,
            mode: mode,
            issuedTrackIds: [seedStableId],
            issuedArtistKeys: [seedTrack.artistKey],
            candidatePool: [],
            cursor: 0,
            totalIssued: 1,
            randomSeed: randomSeed
        )
        session.rebuildPool(library: library)
        return session
    }

    // MARK: 出队

    /// 取一批曲目（返回 stableId；调用方负责真正入队）。
    ///
    /// 硬约束顺序：会话去重 → 播放队列排重 → 同艺人连续上限。
    /// 候选池扫到末尾仍不足时，重扫一遍把上限放宽到 3；绝不放宽去重。
    /// 仍不足则返回空（电台播完），不循环。
    mutating func takeBatch(size: Int, excludingQueued queued: Set<String>) -> [String] {
        guard size > 0, !isExhausted else { return [] }
        let capacity = RadioSessionPolicy.maxSessionTracks - totalIssued
        let limit = min(size, capacity)
        guard limit > 0 else { return [] }

        let start = cursor
        var picked = select(limit: limit, artistCap: RadioSessionPolicy.artistRunLimit, from: start, queued: queued)
        if picked.ids.count < limit, picked.reachedEnd {
            // 标准上限下已经扫到池尾仍不够 → 只放宽「同艺人连续」到 3。
            let relaxed = select(
                limit: limit,
                artistCap: RadioSessionPolicy.relaxedArtistRunLimit,
                from: start,
                queued: queued
            )
            if relaxed.ids.count > picked.ids.count {
                picked = relaxed
            }
        }

        cursor = picked.cursor
        guard !picked.ids.isEmpty else { return [] }

        issuedTrackIds.append(contentsOf: picked.ids)
        issuedArtistKeys.append(contentsOf: picked.artistKeys)
        if issuedArtistKeys.count > RadioSessionPolicy.recentArtistWindow {
            issuedArtistKeys.removeFirst(issuedArtistKeys.count - RadioSessionPolicy.recentArtistWindow)
        }
        totalIssued += picked.ids.count
        return picked.ids
    }

    /// 补池：剩余候选不足一批时，用当前模式重排未发放曲目并接到池尾。
    ///
    /// 已发放的曲目永不回到池里（会话内去重）。
    mutating func replenishIfNeeded(library: RadioLibrarySnapshot) {
        let remaining = max(0, candidatePool.count - cursor)
        guard remaining < RadioSessionPolicy.refillBatchSize else { return }

        let parked = Array(candidatePool[cursor...])
        let parkedIds = Set(parked.map(\.stableId))
        let ranked = Self.rank(library: library, seed: seed, mode: mode, excluding: issuedSet, randomSeed: randomSeed)
        let merged = parked + ranked.filter { !parkedIds.contains($0.stableId) }
        candidatePool = Array(merged.prefix(RadioSessionPolicy.candidatePoolLimit))
        cursor = 0
    }

    /// 切换模式：只重排未发放候选；已发放 / 已入队的曲目不动。
    mutating func applyMode(_ mode: RadioMode, library: RadioLibrarySnapshot) {
        guard self.mode != mode else { return }
        self.mode = mode
        rebuildPool(library: library)
    }

    /// 用当前模式重建未发放候选池（丢弃旧顺序，游标归零）。
    mutating func rebuildPool(library: RadioLibrarySnapshot) {
        candidatePool = Self.rank(
            library: library,
            seed: seed,
            mode: mode,
            excluding: issuedSet,
            randomSeed: randomSeed
        )
        cursor = 0
    }

    // MARK: 内部

    private struct Selection {
        var ids: [String]
        var artistKeys: [String]
        var cursor: Int
        var reachedEnd: Bool
    }

    /// 当前「连续同艺人」长度（issuedArtistKeys 的尾部）。
    private var trailingArtistRun: Int {
        guard let last = issuedArtistKeys.last else { return 0 }
        var run = 0
        for key in issuedArtistKeys.reversed() {
            guard key == last else { break }
            run += 1
        }
        return run
    }

    /// 从 start 扫到池尾，按硬约束取最多 limit 条。
    private func select(limit: Int, artistCap: Int, from start: Int, queued: Set<String>) -> Selection {
        var ids: [String] = []
        var artistKeys: [String] = []
        var run = trailingArtistRun
        var lastArtist = issuedArtistKeys.last
        var index = max(0, start)
        let issued = issuedSet

        while ids.count < limit, index < candidatePool.count {
            let entry = candidatePool[index]
            index += 1
            guard !issued.contains(entry.stableId), !queued.contains(entry.stableId) else { continue }
            let nextRun = lastArtist == entry.artistKey ? run + 1 : 1
            guard nextRun <= artistCap else { continue }
            ids.append(entry.stableId)
            artistKeys.append(entry.artistKey)
            lastArtist = entry.artistKey
            run = nextRun
        }

        return Selection(ids: ids, artistKeys: artistKeys, cursor: index, reachedEnd: index >= candidatePool.count)
    }

    /// 排序（纯函数；同输入 + 同 randomSeed → 同顺序）。
    static func rank(
        library: RadioLibrarySnapshot,
        seed: RadioSeed,
        mode: RadioMode,
        excluding: Set<String>,
        randomSeed: UInt64
    ) -> [RadioPoolEntry] {
        let weights = RadioOrderingWeights.forMode(mode)
        // 先按 stableId 排序：随机抖动的抽取顺序必须与字典 / DB 遍历顺序无关。
        let candidates = library.tracks
            .filter { !excluding.contains($0.stableId) && !$0.isRecentlyPlayed && !$0.isBlacklisted }
            .sorted { $0.stableId < $1.stableId }

        var rng = RecommendationSeededRandom(seed: randomSeed ^ stableHash(seed.trackStableId))
        var scored: [(entry: RadioPoolEntry, score: Double)] = []
        scored.reserveCapacity(candidates.count)
        for track in candidates {
            let popularity = min(1, max(0, track.popularity))
            let sameArtist = track.artistKey == seed.artistKey ? 1.0 : 0.0
            let sameGenre = seed.genreKey != nil && track.genreKey == seed.genreKey ? 1.0 : 0.0
            let jitter = Double.random(in: 0 ..< 1, using: &rng) * RadioSessionPolicy.scoreJitter
            let score = weights.sameArtist * sameArtist
                + weights.sameGenre * sameGenre
                + weights.popularity * popularity
                + weights.obscurity * (1 - popularity)
                + jitter
            scored.append((RadioPoolEntry(stableId: track.stableId, artistKey: track.artistKey), score))
        }
        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-9 { return lhs.score > rhs.score }
            return lhs.entry.stableId < rhs.entry.stableId
        }
        return scored.prefix(RadioSessionPolicy.candidatePoolLimit).map(\.entry)
    }

    /// 字符串稳定散列（FNV-1a 64；禁止 Swift hashValue——每进程随机，无法复现）。
    static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}
