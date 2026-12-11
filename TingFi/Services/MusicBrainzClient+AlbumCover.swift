//
//  MusicBrainzClient+AlbumCover.swift
//  TingFi
//
//  按「专辑名 + 艺人」查 MusicBrainz release，再逐个取 Cover Art Archive 前封面（T15）。
//  只做按需查询，不参与刮削 batch 的调度与限速语义：
//    · 复用手写 UA / 15s 超时 / getJSON 的非 2xx 抛错语义
//    · 查询前 sleep 1s（MusicBrainz 1 req/s 限流要求，与既有搜索同一约束）
//    · 失败返回空数组，不抛给 UI
//

import Foundation

extension MusicBrainzClient {
    static let releaseBase = URL(string: "https://musicbrainz.org/ws/2/release")!

    /// Lucene 查询串（纯函数，便于单测）：release:"专辑" AND artist:"艺人"。
    static func releaseQuery(title: String, artist: String) -> String {
        func clause(_ field: String, _ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let escaped = trimmed
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\(field):\"\(escaped)\""
        }
        return [clause("release", title), clause("artist", artist)]
            .compactMap { $0 }
            .joined(separator: " AND ")
    }

    /// 专辑封面候选（MusicBrainz + Cover Art Archive）。失败/无结果 → 空数组。
    func albumCoverCandidates(title: String, artist: String, limit: Int = 6) async -> [AlbumCoverCandidate] {
        let query = Self.releaseQuery(title: title, artist: artist)
        guard !query.isEmpty else { return [] }

        do {
            try await sleep(Self.requestInterval)
            var components = URLComponents(url: Self.releaseBase, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "fmt", value: "json"),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
            guard let url = components.url else { return [] }
            let object = try await getJSON(url: url, headers: Self.jsonHeaders)
            let releases = (object["releases"] as? [[String: Any]]) ?? []

            var candidates: [AlbumCoverCandidate] = []
            for release in releases.prefix(limit) {
                guard let releaseId = Self.stringValue(release["id"]), !releaseId.isEmpty,
                      let coverURL = try? await coverArtArchiveFront(mbid: releaseId) else { continue }
                candidates.append(AlbumCoverCandidate(
                    source: .musicBrainz,
                    imageURL: coverURL,
                    thumbnailURL: coverURL,
                    releaseTitle: Self.stringValue(release["title"])
                ))
            }
            return candidates
        } catch {
            return []
        }
    }
}
