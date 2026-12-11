//
//  HandoffResolver.swift
//  TingFi
//
//  iPhone ↔ Mac 接力播放（T12）· **跨设备曲目解析**（纯逻辑，IO 由闭包注入）。
//
//  解析顺序（任务包口径）：
//    1. stableId —— 最快路径。同机/同路径布局命中；不命中再走 2。
//    2. contentHash —— 跨端主键。可能命中多首（重复文件），用标题/艺人挑最优；
//       命中即停，**不**再查标题。
//    3. 标题 + 艺人 —— 归一化复用 `RecommendationLibraryMatcher`（繁简 / 多艺人 /
//       版本后缀 / 标点空白同一口径），任一艺人命中即算。
//    4. 全失败 → `.trackMissing`（接收侧提示并降级，不改队列）。
//
//  ⚠️ stableId 是本地身份（= SHA256(标准化 path)），跨设备**不保证一致**；
//  因此它只能当「先试一下」的快路径，不能当唯一标识。
//

import Foundation

/// 候选曲目 + 展示用艺人名（Track 只有 artistId，标题匹配需要艺人名）。
struct HandoffCandidate: Equatable, Sendable {
    let track: Track
    let artistName: String

    init(track: Track, artistName: String = "") {
        self.track = track
        self.artistName = artistName
    }
}

/// 解析结果（接收侧据此播放或提示）。
enum HandoffResolution: Equatable {
    case resume(track: Track, positionSeconds: Double)
    case trackMissing(title: String, artist: String)
}

/// 跨设备解析器：三个查询闭包全部注入，纯逻辑可确定性测试。
struct HandoffResolver: Sendable {
    typealias StableIdLookup = @Sendable (String) async -> HandoffCandidate?
    typealias ContentHashLookup = @Sendable (String) async -> [HandoffCandidate]
    typealias TitleArtistLookup = @Sendable (String, String) async -> [HandoffCandidate]

    let byStableId: StableIdLookup
    let byContentHash: ContentHashLookup
    let byTitleArtist: TitleArtistLookup

    func resolve(_ payload: HandoffPayload) async -> HandoffResolution {
        // 1. 本机 stableId（最快，但不跨设备保证）
        if !payload.stableId.isEmpty,
           let hit = await byStableId(payload.stableId) {
            return .resume(track: hit.track, positionSeconds: payload.positionSeconds)
        }

        // 2. contentHash（跨端主键）；命中即停
        if let hash = payload.contentHash, !hash.isEmpty {
            let candidates = await byContentHash(hash)
            if let best = Self.bestCandidate(in: candidates, payload: payload) {
                return .resume(track: best.track, positionSeconds: payload.positionSeconds)
            }
        }

        // 3. 标题 + 艺人（唯一归一化入口 = RecommendationLibraryMatcher）
        let title = payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = payload.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            let candidates = await byTitleArtist(title, artist)
            if let best = Self.bestCandidate(in: candidates, payload: payload) {
                return .resume(track: best.track, positionSeconds: payload.positionSeconds)
            }
        }

        // 4. 降级：不崩、不改队列
        return .trackMissing(title: payload.title, artist: payload.artist)
    }

    /// 候选挑选：先按标题/艺人键匹配；都匹配不上时，若只有一个候选（hash 强身份）
    /// 仍接受它。多个且都不匹配 → 放弃（避免随机播错歌）。
    static func bestCandidate(in candidates: [HandoffCandidate], payload: HandoffPayload) -> HandoffCandidate? {
        guard !candidates.isEmpty else { return nil }
        let matched = candidates.filter { matches(payload: payload, candidate: $0) }
        if let first = matched.first { return first }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// 标题 + 艺人是否命中（复用唯一归一化入口）。
    static func matches(payload: HandoffPayload, candidate: HandoffCandidate) -> Bool {
        let candidateKeys = RecommendationLibraryMatcher.keys(
            title: candidate.track.title,
            artist: candidate.artistName
        )
        let payloadKeys = RecommendationLibraryMatcher.keys(
            title: payload.title,
            artist: payload.artist
        )
        return RecommendationLibraryMatcher.matches(payloadKeys, libraryKeys: candidateKeys)
    }
}
