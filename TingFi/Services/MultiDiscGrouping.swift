//
//  MultiDiscGrouping.swift
//  TingFi
//
//  多碟专辑识别 / 合并建议 / 组内排序 / 合并撤销记录（T15）。
//
//  全部是纯逻辑（无数据库、无 UI、无网络），可直接单测。
//

import Foundation

// MARK: - 输入 / 输出模型

/// 参与识别的专辑快照（由 DB 层或视图层构建；纯逻辑不认识 GRDB）。
struct MultiDiscAlbumCandidate: Equatable, Sendable {
    let albumId: Int64
    let title: String
    let artistKey: String?
    let trackCount: Int
}

/// 建议合并组里的一个成员专辑
struct MultiDiscMergeMember: Identifiable, Equatable, Sendable {
    let id: Int64
    let title: String
    let discNumber: Int?
    let trackCount: Int
}

/// 需要用户显式确认的歧义
enum MultiDiscAmbiguity: Equatable, Sendable {
    /// 归一后的专辑名与库中另一张（非本组）专辑同名
    case existingAlbumConflict(String)
    /// 组内出现重复碟号（多半不是同一套多碟专辑）
    case duplicateDiscNumber(Int)
}

/// 一条「建议合并」结果。members 只含带碟号标记的专辑。
struct MultiDiscMergeSuggestion: Identifiable, Equatable, Sendable {
    /// 归一后的专辑名（展示用，保留原大小写）
    let normalizedTitle: String
    /// 艺人分组键（比较用，已归一）
    let artistKey: String
    /// 按碟号排序后的成员
    let members: [MultiDiscMergeMember]
    /// 歧义项；非空 = UI 必须显式提示后才允许合并
    let ambiguities: [MultiDiscAmbiguity]

    var id: String { "\(artistKey)|\(normalizedTitle.lowercased())" }
    var memberAlbumIds: [Int64] { members.map(\.id) }
    var totalTrackCount: Int { members.reduce(0) { $0 + $1.trackCount } }
    var isAmbiguous: Bool { !ambiguities.isEmpty }

    /// 目标专辑：曲目多者优先，并列取 id 小者。
    /// 合并只改曲目归属，目标专辑本身保持不变。
    var targetAlbumId: Int64 {
        members.max { lhs, rhs in
            if lhs.trackCount != rhs.trackCount { return lhs.trackCount < rhs.trackCount }
            return lhs.id > rhs.id
        }?.id ?? members[0].id
    }
}

// MARK: - 专辑名解析

enum MultiDiscNaming {
    /// 解析专辑名里的碟号标记。
    /// - Returns: 归一后的专辑名 + 碟号；没有碟号标记 → nil
    static func parse(_ rawTitle: String) -> (base: String, disc: Int)? {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        if let parsed = parseBracketed(title) { return parsed }
        if let parsed = parseSeparated(title) { return parsed }
        return parseTrailingToken(title)
    }

    /// 只有归一后的专辑名（无碟号标记 → nil）
    static func baseTitle(_ rawTitle: String) -> String? {
        parse(rawTitle)?.base
    }

    /// 标题比较键：去首尾空白、大小写/变音符/全半角不敏感、连续空白折叠。
    static func comparisonKey(_ title: String) -> String {
        normalizedWhitespace(
            title.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        )
    }

    /// 艺人分组键：优先专辑艺人名（归一），缺失则用 artistId。
    /// 两者都缺失 → nil（不参与分组，防跨艺人误合并）。
    static func artistKey(albumArtist: String?, artistId: Int64?) -> String? {
        if let value = albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return comparisonKey(value)
        }
        if let artistId { return "id:\(artistId)" }
        return nil
    }

    // MARK: 内部

    private static func parseBracketed(_ title: String) -> (base: String, disc: Int)? {
        let pairs: [(open: String, close: String)] = [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")]
        for pair in pairs {
            guard title.hasSuffix(pair.close) else { continue }
            let body = title.dropLast(pair.close.count)
            guard let openRange = body.range(of: pair.open, options: .backwards) else { continue }
            let content = String(body[openRange.upperBound...])
            guard let disc = discNumber(fromToken: content) else { continue }
            if let base = cleanBase(String(body[..<openRange.lowerBound])), !base.isEmpty {
                return (base, disc)
            }
        }
        return nil
    }

    private static func parseSeparated(_ title: String) -> (base: String, disc: Int)? {
        // 长分隔符优先，避免 "- " 先切走 " - Disc 1" 的前半截
        let separators = [" - ", " – ", " — ", " -", " –", " —", "-", "–", "—", ":", "："]
        for separator in separators {
            guard let range = title.range(of: separator, options: .backwards) else { continue }
            let content = String(title[range.upperBound...])
            guard let disc = discNumber(fromToken: content) else { continue }
            if let base = cleanBase(String(title[..<range.lowerBound])), !base.isEmpty {
                return (base, disc)
            }
        }
        return nil
    }

    private static func parseTrailingToken(_ title: String) -> (base: String, disc: Int)? {
        let tokens = title.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count >= 2 else { return nil }
        // 尾 token（"CD1"）→ 尾两个 token（"Disc 1"）
        for take in 1 ... 2 where tokens.count > take {
            let tail = tokens.suffix(take).joined(separator: " ")
            guard let disc = discNumber(fromToken: tail) else { continue }
            if let base = cleanBase(tokens.dropLast(take).joined(separator: " ")), !base.isEmpty {
                return (base, disc)
            }
        }
        return nil
    }

    /// "Disc 1" / "disc2" / "CD-1" / "碟 1" / "ＤＩＳＣ１" → 碟号
    static func discNumber(fromToken rawToken: String) -> Int? {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.widthInsensitive], locale: nil)
            .lowercased()
        for prefix in ["disc", "disk", "cd", "碟"] where token.hasPrefix(prefix) {
            var rest = String(token.dropFirst(prefix.count))
            rest = rest.trimmingCharacters(in: .whitespaces)
            rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: ".：#-"))
            guard !rest.isEmpty,
                  rest.allSatisfy({ $0.isNumber }),
                  let value = Int(rest),
                  (1 ..< 100).contains(value) else { continue }
            return value
        }
        return nil
    }

    private static func cleanBase(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = value.last, "-–—:：".contains(last) {
            value.removeLast()
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let collapsed = normalizedWhitespace(value)
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func normalizedWhitespace(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

// MARK: - 建议合并组

enum MultiDiscGrouping {
    /// 生成建议合并组（只出建议，不写库）。
    ///
    /// 判据：
    /// 1. 同一艺人键（专辑艺人优先，其次 artistId；都缺失不分组）
    /// 2. 归一后的专辑名相同（大小写不敏感）
    /// 3. 组成员 >= 2
    /// 4. 组成员必须带碟号标记（无标记的专辑不进组）
    static func suggestions(from albums: [MultiDiscAlbumCandidate]) -> [MultiDiscMergeSuggestion] {
        struct GroupKey: Hashable {
            let artist: String
            let base: String
        }

        var groups: [GroupKey: [(album: MultiDiscAlbumCandidate, base: String, disc: Int)]] = [:]
        for album in albums {
            guard let artist = album.artistKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !artist.isEmpty,
                  let parsed = MultiDiscNaming.parse(album.title) else { continue }
            let baseKey = MultiDiscNaming.comparisonKey(parsed.base)
            guard !baseKey.isEmpty else { continue }
            let key = GroupKey(artist: MultiDiscNaming.comparisonKey(artist), base: baseKey)
            groups[key, default: []].append((album, parsed.base, parsed.disc))
        }

        var results: [MultiDiscMergeSuggestion] = []
        for (key, entries) in groups where entries.count >= 2 {
            let memberIds = Set(entries.map { $0.album.albumId })
            let members = entries
                .map {
                    MultiDiscMergeMember(
                        id: $0.album.albumId,
                        title: $0.album.title,
                        discNumber: $0.disc,
                        trackCount: $0.album.trackCount
                    )
                }
                .sorted { lhs, rhs in
                    switch (lhs.discNumber, rhs.discNumber) {
                    case let (left?, right?): if left != right { return left < right }
                    case (nil, _?): return false
                    case (_?, nil): return true
                    case (nil, nil): break
                    }
                    if lhs.title != rhs.title { return lhs.title < rhs.title }
                    return lhs.id < rhs.id
                }
            guard members.count >= 2 else { continue }

            var ambiguities: [MultiDiscAmbiguity] = []
            // 与库中其它同名专辑冲突（同一艺人键、非本组）
            for album in albums where !memberIds.contains(album.albumId) {
                guard let artist = album.artistKey.map({ MultiDiscNaming.comparisonKey($0) }),
                      artist == key.artist,
                      MultiDiscNaming.comparisonKey(album.title) == key.base else { continue }
                ambiguities.append(.existingAlbumConflict(album.title))
            }
            // 组内碟号重复
            let discs = members.compactMap(\.discNumber)
            let duplicated = Dictionary(grouping: discs, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            ambiguities.append(contentsOf: duplicated.map { .duplicateDiscNumber($0) })

            results.append(MultiDiscMergeSuggestion(
                normalizedTitle: entries.first?.base ?? "",
                artistKey: key.artist,
                members: members,
                ambiguities: ambiguities
            ))
        }

        return results.sorted {
            if $0.normalizedTitle != $1.normalizedTitle {
                return $0.normalizedTitle.localizedStandardCompare($1.normalizedTitle) == .orderedAscending
            }
            return $0.artistKey < $1.artistKey
        }
    }
}

// MARK: - 合并后排序

enum AlbumTrackOrder {
    /// 按（碟号, 曲目号）升序；未知碟号 / 未知曲目号排在后面，
    /// 且同未知段内保持原有相对顺序（用下标做稳定排序的兜底比较）。
    static func sorted<T>(
        _ items: [T],
        discNumber: (T) -> Int?,
        trackNumber: (T) -> Int?
    ) -> [T] {
        items.enumerated()
            .sorted { lhs, rhs in
                let leftDisc = discNumber(lhs.element) ?? Int.max
                let rightDisc = discNumber(rhs.element) ?? Int.max
                if leftDisc != rightDisc { return leftDisc < rightDisc }
                if leftDisc == Int.max { return lhs.offset < rhs.offset }
                let leftTrack = trackNumber(lhs.element) ?? Int.max
                let rightTrack = trackNumber(rhs.element) ?? Int.max
                if leftTrack != rightTrack { return leftTrack < rightTrack }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

// MARK: - 撤销记录

/// 一次合并的撤销凭据（只记 DB 层事实，不含音频文件改动 —— 合并不碰文件）。
struct AlbumMergeUndoRecord: Codable, Equatable, Sendable {
    struct MemberAlbum: Codable, Equatable, Sendable {
        let id: Int64
        let title: String
        let artistId: Int64?
        let year: Int?
        let albumArtist: String?
        let artistIds: [Int64]
    }

    struct TrackMove: Codable, Equatable, Sendable {
        let stableId: String
        let albumId: Int64
    }

    let targetAlbumId: Int64
    /// 合并后的专辑名（= 归一后的名字）
    let targetTitle: String
    /// 目标专辑合并前的原名（撤销时还原）
    let targetOriginalTitle: String
    let memberAlbums: [MemberAlbum]
    let moves: [TrackMove]
    let createdAt: Date
}

/// 「撤销上一次合并」的持久化（只保留最近一条）。
struct AlbumMergeUndoStore {
    static let defaultsKey = "tingfi.albumMerge.lastUndo"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AlbumMergeUndoRecord? {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(AlbumMergeUndoRecord.self, from: data)
    }

    func save(_ record: AlbumMergeUndoRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
