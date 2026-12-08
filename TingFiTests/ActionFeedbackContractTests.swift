//
//  ActionFeedbackContractTests.swift
//  TingFiTests
//
//  批 5（2026-12-08，审计 E01/E02/E03/E04）静态契约：写入口失败不得静默。
//
//  背景：iOS 收藏 / 删除 / 歌单写入口此前 catch 里只打日志，Mac 侧用 `try?` 吞错；
//  这类缺口编译、lint、单测都抓不到。契约按「文件清单 + 每文件 didFail 命中数」fail-closed：
//    · 文件读不到 → 失败（不允许因为路径改名就静默通过）；
//    · 新增写入口忘了 `didFail` → 失败；
//    · Mac 两个文件里被点名的 `try?` 片段必须清零（改回吞错即红）。
//

import Foundation
import Testing

private enum ActionFeedbackContract {
    static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// iOS 写入口文件：收藏（E01）/ 删除（E02）/ 歌单（E03）/ 曲库刷新（E05）。
    static let failureFeedbackRequiredFiles: [String] = [
        "TingFi/Views/Player/TrackRowView.swift",
        "TingFi/Views/Albums/AlbumViews+TrackRow.swift",
        "TingFi/Views/Playlists/PlaylistTrackRowView.swift",
        "TingFi/Views/Player/PlayerView+TitleAndLyrics.swift",
        "TingFi/Views/Library/TrackListView.swift",
        "TingFi/Views/Library/TrackBulkSelection.swift",
        "TingFi/Views/Library/BulkPlaylistSelectionView.swift",
        "TingFi/Views/Artists/ArtistRowViews.swift",
        "TingFi/Views/Library/SearchResultsViews+SongRow.swift",
        "TingFi/Views/Player/CollapsiblePlayerControls.swift",
        "TingFi/Views/Library/DuplicateSongsView.swift",
        "TingFi/Views/Playlists/PlaylistsScreen.swift",
        "TingFi/Views/Playlists/PlaylistSelectionView.swift",
        "TingFi/Views/Playlists/PlaylistManagementView.swift",
        "TingFi/ContentView.swift",
    ]

    /// Mac 侧必须改用 do/catch + NSAlert 的片段（E04）。
    static let forbiddenMacSwallowPatterns: [(file: String, pattern: String)] = [
        ("TingFi/Mac/MacPlayerView+PlayerSection.swift", "try? appCoordinator.toggleFavorite"),
        ("TingFi/Mac/MacTrackContextMenu.swift", "try? appCoordinator.toggleFavorite"),
        ("TingFi/Mac/MacTrackContextMenu.swift", "try? appCoordinator.addToPlaylist"),
        ("TingFi/Mac/MacTrackContextMenu.swift", "try? appCoordinator.removeFromPlaylist"),
    ]

    /// 剥掉行注释后统计命中数（注释里提到 `didFail` 不算反馈）。
    /// 失败反馈的两个合法出口：直接 `didFail`，或删除路径走唯一 helper
    /// `TrackDeletionFeedback.present`（E02 要求「不为每处复制文案判断」）。
    static let failureFeedbackNeedles = ["didFail(", "TrackDeletionFeedback.present("]

    static func codeOccurrences(of needle: String, in source: String) -> Int {
        source.split(separator: "\n", omittingEmptySubsequences: false).reduce(into: 0) { count, rawLine in
            let code = rawLine.components(separatedBy: "//").first ?? ""
            count += code.components(separatedBy: needle).count - 1
        }
    }
}

@Suite("动作失败反馈静态契约（批 5）")
struct ActionFeedbackContractTests {
    @Test("iOS 写入口文件均至少一处失败反馈", arguments: ActionFeedbackContract.failureFeedbackRequiredFiles)
    func failureSiteHasFeedback(file: String) throws {
        let url = ActionFeedbackContract.repositoryRoot.appendingPathComponent(file)
        let source = try String(contentsOf: url, encoding: .utf8)
        let hits = ActionFeedbackContract.failureFeedbackNeedles.reduce(0) { total, needle in
            total + ActionFeedbackContract.codeOccurrences(of: needle, in: source)
        }
        #expect(hits >= 1, "\(file) 的失败路径缺少 didFail / TrackDeletionFeedback.present —— 用户点了按钮失败会静默")
    }

    @Test("Mac 侧 try? 吞错已清零", arguments: ActionFeedbackContract.forbiddenMacSwallowPatterns)
    func macSwallowPatternGone(file: String, pattern: String) throws {
        let url = ActionFeedbackContract.repositoryRoot.appendingPathComponent(file)
        let source = try String(contentsOf: url, encoding: .utf8)
        let hits = ActionFeedbackContract.codeOccurrences(of: pattern, in: source)
        #expect(hits == 0, "\(file) 仍存在吞错写法：\(pattern)")
    }

    @Test("Mac 失败提示复用 MacM3UActions.showAlert")
    func macReusesSharedAlert() throws {
        for file in [
            "TingFi/Mac/MacPlayerView+PlayerSection.swift",
            "TingFi/Mac/MacTrackContextMenu.swift",
        ] {
            let url = ActionFeedbackContract.repositoryRoot.appendingPathComponent(file)
            let source = try String(contentsOf: url, encoding: .utf8)
            let hits = ActionFeedbackContract.codeOccurrences(of: "MacM3UActions.showAlert(", in: source)
            #expect(hits >= 1, "\(file) 未复用 MacM3UActions.showAlert 的失败提示")
        }
    }
}
