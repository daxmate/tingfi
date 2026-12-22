//
//  WebDAVEntryListModel.swift
//  TingFi
//
//  网络曲库浏览页的**纯逻辑**（2026-12-22，列表体验对齐本地曲库）：
//  - 条目分类（目录 / 音频 / 其它）、筛选（名称包含 + 类型）、排序（名称 / 大小 / 修改时间 / 类型）；
//  - entry → stableId（复用 WebDAVLibraryIdentity 唯一实现，不手拼 hash）；
//  - 入库状态判定（未启用 / 根外 / 根内未入库 / 已入库）与右键菜单可用项判定。
//
//  无 SwiftUI / AppKit / 数据库 IO：可被视图、模型与本地单测共用同一份判据。
//

import Foundation

// MARK: - 条目分类（复用 RemoteEntryListModel 的共享纯逻辑）

typealias WebDAVEntryKind = RemoteEntryKind

extension WebDAVEntry {
    /// 目录优先；非目录按「可播放音频扩展名白名单唯一入口」判定音频，其余归其它文件。
    var kind: WebDAVEntryKind {
        if isDirectory { return .directory }
        return WebDAVPath.isPlayableAudio(name: displayName, isDirectory: false) ? .audio : .other
    }
}

extension WebDAVEntry: RemoteEntryListable {
    var listDisplayName: String { displayName }
    var listTieBreakID: String { href }
    var listIsDirectory: Bool { isDirectory }
    var listContentLength: Int64? { contentLength }
    var listModifiedDate: Date? { lastModified }
    var listKind: RemoteEntryKind { kind }
}

// MARK: - 远端身份（复用唯一实现）

enum WebDAVEntryIdentity {
    /// 条目的规范远端路径（唯一口径仍是 WebDAVPath.remotePath）。
    static func remotePath(for entry: WebDAVEntry, baseURL: URL, currentPath: String) -> String {
        WebDAVPath.remotePath(for: entry, basePath: baseURL.path, currentPath: currentPath)
    }

    /// 条目稳定身份 = WebDAVLibraryIdentity.stableID(baseURL:remotePath:)，不得另拼字符串。
    static func stableID(for entry: WebDAVEntry, baseURL: URL, currentPath: String) -> String {
        let remote = remotePath(for: entry, baseURL: baseURL, currentPath: currentPath)
        return WebDAVLibraryIdentity.stableID(baseURL: baseURL, remotePath: remote)
    }
}

// MARK: - 筛选

typealias WebDAVEntryFilter = RemoteEntryFilter

enum WebDAVEntryFiltering {
    static func filtered(_ entries: [WebDAVEntry], filter: WebDAVEntryFilter) -> [WebDAVEntry] {
        RemoteEntryFiltering.filtered(entries, filter: filter)
    }
}

// MARK: - 排序

typealias WebDAVEntrySortField = RemoteEntrySortField
typealias WebDAVEntrySortDirection = RemoteEntrySortDirection
typealias WebDAVEntrySortSpec = RemoteEntrySortSpec

enum WebDAVEntrySorting {
    /// 先筛后排（displayed 的唯一组合入口；共享实现见 RemoteEntrySorting）。
    static func displayed(
        _ entries: [WebDAVEntry],
        filter: WebDAVEntryFilter,
        sort: WebDAVEntrySortSpec?
    ) -> [WebDAVEntry] {
        RemoteEntrySorting.displayed(entries, filter: filter, sort: sort)
    }

    static func sorted(_ entries: [WebDAVEntry], by spec: WebDAVEntrySortSpec?) -> [WebDAVEntry] {
        RemoteEntrySorting.sorted(entries, by: spec)
    }

    static func compare(_ lhs: WebDAVEntry, _ rhs: WebDAVEntry, spec: WebDAVEntrySortSpec) -> Bool {
        RemoteEntrySorting.compare(lhs, rhs, spec: spec)
    }
}

// MARK: - 入库状态

/// 条目相对于「入库目录 + 曲库行」的状态。
enum WebDAVEntryLibraryState: Equatable, Sendable {
    /// 未启用入库，或条目不在入库根目录内。
    case unavailable
    /// 在入库根目录内，但曲库里还没有对应行（未扫描 / 扫描未完成）。
    case indexedNotInDatabase
    /// 在入库根目录内且曲库命中（可复用本地曲库菜单）。
    case installed
}

enum WebDAVEntryLibraryMembership {
    static func state(
        libraryRoot: String,
        remotePath: String,
        hasLibraryTrack: Bool
    ) -> WebDAVEntryLibraryState {
        guard let root = WebDAVLibraryRoot.normalize(libraryRoot), !root.isEmpty,
              WebDAVLibraryRoot.contains(remotePath: remotePath, root: root) else {
            return .unavailable
        }
        return hasLibraryTrack ? .installed : .indexedNotInDatabase
    }
}

// MARK: - 右键菜单可用项（判据唯一入口）

/// WebDAV 条目可用菜单动作。`editTags` 在 WebDAV 上映射到刮削（绝不打开本地标签编辑器）；
/// 本批不提供 `moveToTrash`（不做远端 DELETE）。
enum WebDAVEntryContextAction: String, CaseIterable, Sendable {
    case play
    case playNext
    case radio
    case favorite
    case addToPlaylist
    case lyricAlignment
    case songDetail
    case showArtist
    case showAlbum
    case scrape
    case editTags
    case moveToTrash
}

enum WebDAVEntryMenuPolicy {
    static func actions(for state: WebDAVEntryLibraryState) -> Set<WebDAVEntryContextAction> {
        switch state {
        case .installed:
            return [
                .play,
                .playNext,
                .radio,
                .favorite,
                .addToPlaylist,
                .lyricAlignment,
                .songDetail,
                .showArtist,
                .showAlbum,
                .editTags,
            ]
        case .unavailable, .indexedNotInDatabase:
            return [.play, .playNext, .scrape]
        }
    }

    /// 未入库（含根外 / 未启用）时菜单给出「先设为入库目录」提示。
    static func showsLibraryHint(for state: WebDAVEntryLibraryState) -> Bool {
        state != .installed
    }
}

// MARK: - 展示格式

enum WebDAVEntryFormatting {
    /// 时长（毫秒）→ m:ss / h:mm:ss；nil / 非正数 → nil（列留空）。
    static func durationText(milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        let totalSeconds = milliseconds / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - 视图模式

typealias WebDAVLibraryViewMode = RemoteEntryViewMode
