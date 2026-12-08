//
//  FavoritesStoreTests.swift
//  TingFiTests
//
//  收藏唯一事实源（FavoritesStore）的行为 + 形状契约（2026-12-08 UI 刷新批 2）。
//
//  两层：
//   1. **行为**：reader 注入 → 快照覆盖；.favoritesChanged → 重读；读库失败保留旧值。
//   2. **形状**：曾经各存一份 @State isFavorite 的 6 个视图必须（a）不再有本地收藏状态、
//      （b）出现 FavoritesStore 读取。静态契约 fail-closed：文件读不到 = 红。
//
//  为什么形状也要测：批 1 只补了「通知有人听」，收藏展示仍可能在某个视图里留一份本地副本
//  —— 编译、跑起来都正常，只有两个视图对同一首歌给出不同红心时才暴露。CI 用本契约拦。
//
import Foundation
import Testing

@testable import TingFi

// SCAN-BEGIN —— 纯逻辑（只用 Foundation 字符串/正则 API，不碰文件系统）——
// 反向验证时可用同一段代码在 macOS 上独立编译执行（见批 2 报告）。

enum FavoritesStoreViewContract {
    /// 曾经 6 处各自持有的本地收藏状态（PlayerView 由 +TitleAndLyrics/+PlaybackSupport 分片消费）
    static let viewPaths: [String] = [
        "TingFi/Views/Player/PlayerView.swift",
        "TingFi/Views/Player/TrackRowView.swift",
        "TingFi/Views/Albums/AlbumViews+TrackRow.swift",
        "TingFi/Views/Library/SearchResultsViews+SongRow.swift",
        "TingFi/Views/Artists/ArtistRowViews.swift",
        "TingFi/Views/Playlists/PlaylistTrackRowView.swift",
    ]

    /// 本地收藏状态声明（`@State var isFavorite` / `@State private var isFavorite`，允许多行）
    static let localStatePattern = #"@State\s+(?:private\s+)?var\s+isFavorite\b"#

    /// 唯一事实源的读取形态（`@Environment(FavoritesStore.self)`）
    static let storeReadMarker = "@Environment(FavoritesStore.self)"

    /// 返回命中数（> 0 = 违规）
    static func localFavoriteStateCount(in source: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: localStatePattern) else { return 0 }
        let range = NSRange(source.startIndex..., in: source)
        return regex.numberOfMatches(in: source, range: range)
    }
}

// SCAN-END

@Suite(.serialized)
@MainActor
struct FavoritesStoreTests {
    private enum TestFailure: Error {
        case readFailed
    }

    @Test func refreshPopulatesSnapshotFromReader() {
        let store = FavoritesStore(reader: { ["a", "b"] })

        #expect(store.isFavorite("a"))
        #expect(store.isFavorite("b"))
        #expect(!store.isFavorite("c"))
        #expect(store.favoriteIds == ["a", "b"])
    }

    @Test func favoritesChangedNotificationRefreshesSnapshot() async throws {
        var ids: Set<String> = ["a", "b"]
        let store = FavoritesStore(reader: { ids })
        #expect(store.isFavorite("a"))

        ids = ["b"]
        NotificationCenter.default.post(name: .favoritesChanged, object: nil)

        // store 在事件里异步重读（Task @MainActor）；等它落地，最多 ~0.5s
        for _ in 0 ..< 50 {
            if !store.isFavorite("a") { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(store.favoriteIds == ["b"])
        #expect(!store.isFavorite("a"))
    }

    @Test func readerFailureKeepsPreviousSnapshot() {
        var shouldThrow = false
        let store = FavoritesStore(reader: {
            if shouldThrow { throw TestFailure.readFailed }
            return ["a"]
        })
        #expect(store.isFavorite("a"))

        shouldThrow = true
        store.refresh()

        #expect(store.isFavorite("a"), "读库失败不得清空旧快照")
        #expect(store.favoriteIds == ["a"])
    }

    // MARK: - 形状契约

    @Test func scannerCatchesLocalStateAndIgnoresStoreReads() {
        // 契约自证：该抓的抓、不该抓的不误报（防契约空转）
        #expect(FavoritesStoreViewContract.localFavoriteStateCount(in: "@State private var isFavorite = false") == 1)
        #expect(FavoritesStoreViewContract.localFavoriteStateCount(in: "@State var isFavorite = false") == 1)
        #expect(FavoritesStoreViewContract.localFavoriteStateCount(in: "@State\n    private var isFavorite = false") == 1)
        #expect(FavoritesStoreViewContract.localFavoriteStateCount(in: "favorites.isFavorite(track.stableId)") == 0)
        #expect(FavoritesStoreViewContract.localFavoriteStateCount(in: "let isFavorite = false") == 0)
    }

    @Test func viewsDoNotOwnLocalFavoriteState() throws {
        let root = Self.repositoryRoot
        for relativePath in FavoritesStoreViewContract.viewPaths {
            let url = root.appendingPathComponent(relativePath)
            let source = try String(contentsOf: url, encoding: .utf8)
            let hits = FavoritesStoreViewContract.localFavoriteStateCount(in: source)
            #expect(hits == 0, "\(relativePath) 仍有 \(hits) 处本地收藏状态（应改读 FavoritesStore）")
        }
    }

    @Test func viewsReadFavoritesStore() throws {
        let root = Self.repositoryRoot
        for relativePath in FavoritesStoreViewContract.viewPaths {
            let url = root.appendingPathComponent(relativePath)
            let source = try String(contentsOf: url, encoding: .utf8)
            #expect(
                source.contains(FavoritesStoreViewContract.storeReadMarker),
                "\(relativePath) 未接 FavoritesStore（缺少 \(FavoritesStoreViewContract.storeReadMarker)）"
            )
        }
    }

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
