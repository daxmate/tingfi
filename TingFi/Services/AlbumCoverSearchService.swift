//
//  AlbumCoverSearchService.swift
//  TingFi
//
//  专辑封面按需搜索（T15）。
//    · 查询：MusicBrainz release + Cover Art Archive、Discogs database/search?type=release
//      —— 复用既有 client 的 UA / 超时 / 限速 / 鉴权语义，不新增调度与 batch 逻辑
//    · 写入：唯一走 TagWriterService（与标签编辑器的「自定义封面」同一实现），
//      再复用 ArtworkManager.forceRefreshArtwork 刷新缓存
//    · 不缓存图片到仓库、不外传；只把候选 URL 交给 UI 展示
//

import Foundation

/// 封面来源（只用于 UI 标注与排序）
enum AlbumCoverSource: String, CaseIterable, Sendable {
    case musicBrainz
    case discogs

    var displayName: String {
        switch self {
        case .musicBrainz: return "MusicBrainz"
        case .discogs: return "Discogs"
        }
    }
}

/// 一个候选封面
struct AlbumCoverCandidate: Identifiable, Equatable, Sendable {
    let source: AlbumCoverSource
    let imageURL: URL
    let thumbnailURL: URL
    let releaseTitle: String?

    var id: String { "\(source.rawValue)|\(imageURL.absoluteString)" }
}

/// 一次搜索的结果（空态 / 部分源失败都用它表达）
struct AlbumCoverSearchOutcome: Equatable, Sendable {
    var candidates: [AlbumCoverCandidate] = []
    var hadError = false
    var discogsConfigured = false

    var isEmpty: Bool { candidates.isEmpty }
}

/// 写入结果（只统计，不抛错：单曲失败不影响其它曲目）
struct AlbumCoverApplyReport: Equatable, Sendable {
    var written = 0
    var skippedUnsupported = 0
    var failed = 0
    var attempted = 0
}

enum AlbumCoverSearchService {
    /// 搜索候选封面。两个源并行；任一源失败只记 hadError，不影响另一源。
    static func search(title: String, artist: String) async -> AlbumCoverSearchOutcome {
        let albumTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistName = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumTitle.isEmpty else { return AlbumCoverSearchOutcome() }

        let discogs = await MainActor.run { DiscogsAPIService.shared }
        let discogsConfigured = discogs.isConfigured

        async let musicBrainzTask = MusicBrainzClient().albumCoverCandidates(
            title: albumTitle,
            artist: artistName
        )
        async let discogsTask = fetchDiscogs(
            service: discogs,
            configured: discogsConfigured,
            title: albumTitle,
            artist: artistName
        )

        let musicBrainz = await musicBrainzTask
        let discogsOutcome = await discogsTask
        let merged = merge(musicBrainz: musicBrainz, discogs: discogsOutcome.candidates)

        return AlbumCoverSearchOutcome(
            candidates: merged,
            hadError: discogsOutcome.hadError,
            discogsConfigured: discogsConfigured
        )
    }

    /// 按源顺序合并 + 按图片 URL 去重（纯函数，可单测）。
    static func merge(
        musicBrainz: [AlbumCoverCandidate],
        discogs: [AlbumCoverCandidate]
    ) -> [AlbumCoverCandidate] {
        var seen = Set<String>()
        return (musicBrainz + discogs).filter { seen.insert($0.imageURL.absoluteString).inserted }
    }

    /// 把封面写到专辑内每首可写格式的曲目（复用 TagWriterService 唯一写入实现）。
    /// 任何单曲失败只计数，不中断；全部结束后刷新封面缓存与列表。
    @MainActor
    static func applyCover(
        data: Data,
        to tracks: [Track],
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> AlbumCoverApplyReport {
        var report = AlbumCoverApplyReport()
        let writable = tracks.filter {
            TagWriterService.writableExtensions.contains(
                LibraryRoot.absoluteURL(forStoredPath: $0.path).pathExtension.lowercased()
            )
        }
        report.attempted = writable.count
        report.skippedUnsupported = tracks.count - writable.count
        guard !writable.isEmpty else { return report }

        for (index, track) in writable.enumerated() {
            let url = LibraryRoot.absoluteURL(forStoredPath: track.path)
            do {
                _ = try await Task.detached(priority: .userInitiated) { () -> Bool in
                    var request = TagWriteRequest()
                    request.coverData = data
                    _ = try TagWriterService.writeTags(to: url, request: request)
                    return true
                }.value
                report.written += 1
                _ = await ArtworkManager.shared.forceRefreshArtwork(for: track)
            } catch {
                report.failed += 1
                AppLog.warn(.scrape, "⚠️ Album cover write failed: \(LibraryRoot.absolutePath(forStoredPath: track.path))")
            }
            onProgress?(index + 1, writable.count)
        }

        if report.written > 0 {
            NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
        }
        return report
    }

    private static func fetchDiscogs(
        service: DiscogsAPIService,
        configured: Bool,
        title: String,
        artist: String
    ) async -> (candidates: [AlbumCoverCandidate], hadError: Bool) {
        guard configured else { return ([], false) }
        do {
            let hits = try await service.searchReleaseCovers(albumTitle: title, artist: artist)
            return (hits.map {
                AlbumCoverCandidate(
                    source: .discogs,
                    imageURL: $0.imageURL,
                    thumbnailURL: $0.thumbnailURL,
                    releaseTitle: $0.title
                )
            }, false)
        } catch {
            return ([], true)
        }
    }
}
