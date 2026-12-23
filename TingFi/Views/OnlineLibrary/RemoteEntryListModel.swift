//
//  RemoteEntryListModel.swift
//  TingFi
//
//  网络曲库浏览页（WebDAV / SMB）共用的列表纯逻辑（2026-12-22，SMB-3 抽自 WebDAVEntryListModel）：
//  - 条目分类（目录 / 音频 / 其它）；
//  - 筛选（名称包含 + 类型）；
//  - 排序（名称 / 大小 / 修改时间 / 类型；目录恒排最前、未知值恒末尾、同值按 tie-break 稳定）；
//  - 视图模式（列表 / 网格）。
//
//  WebDAVEntryListModel 保留原类型名（typealias）与原有行为；SMBEntryListModel 只做 SMBEntry 适配与菜单判据，
//  不另写第二套筛选 / 排序判据。
//

import Foundation

// MARK: - 条目分类

enum RemoteEntryKind: String, CaseIterable, Identifiable, Sendable {
    case audio
    case directory
    case other

    var id: String { rawValue }
}

/// 列表排序 / 筛选所需的通用条目视图；由各协议条目实现（WebDAVEntry / SMBEntry）。
protocol RemoteEntryListable {
    var listDisplayName: String { get }
    var listTieBreakID: String { get }
    var listIsDirectory: Bool { get }
    var listContentLength: Int64? { get }
    var listModifiedDate: Date? { get }
    var listKind: RemoteEntryKind { get }
}

// MARK: - 筛选

struct RemoteEntryFilter: Equatable, Sendable {
    /// 名称包含（忽略大小写 / 变音符；空白 = 不限）。
    var nameContains: String = ""
    /// 类型（nil = 全部）。
    var kind: RemoteEntryKind?

    var isEmpty: Bool {
        nameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && kind == nil
    }
}

enum RemoteEntryFiltering {
    static func filtered<T: RemoteEntryListable>(_ entries: [T], filter: RemoteEntryFilter) -> [T] {
        let needle = filter.nameContains.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            if let kind = filter.kind, entry.listKind != kind { return false }
            guard !needle.isEmpty else { return true }
            return entry.listDisplayName.range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive]
            ) != nil
        }
    }
}

// MARK: - 排序

enum RemoteEntrySortField: String, CaseIterable, Hashable, Sendable {
    case name
    case size
    case modifiedDate
    case type
}

enum RemoteEntrySortDirection: String, Hashable, Sendable {
    case ascending
    case descending
}

struct RemoteEntrySortSpec: Equatable, Sendable {
    var field: RemoteEntrySortField = .name
    var direction: RemoteEntrySortDirection = .ascending
}

enum RemoteEntrySorting {
    /// 先筛后排（displayed 的唯一组合入口）。
    static func displayed<T: RemoteEntryListable>(
        _ entries: [T],
        filter: RemoteEntryFilter,
        sort: RemoteEntrySortSpec?
    ) -> [T] {
        sorted(RemoteEntryFiltering.filtered(entries, filter: filter), by: sort)
    }

    /// nil = 保持输入顺序（服务端顺序）；否则按字段 + 方向排序。
    /// 未知值（nil 大小 / nil 修改时间）恒排末尾，不随方向翻转；同值用 tie-break 兜底，结果可重复。
    static func sorted<T: RemoteEntryListable>(_ entries: [T], by spec: RemoteEntrySortSpec?) -> [T] {
        guard let spec else { return entries }
        return entries.sorted { lhs, rhs in
            compare(lhs, rhs, spec: spec)
        }
    }

    static func compare<T: RemoteEntryListable>(_ lhs: T, _ rhs: T, spec: RemoteEntrySortSpec) -> Bool {
        // 目录恒优先：先于字段与方向判定，任何排序字段与升/降序下目录都排在最前。
        if lhs.listIsDirectory != rhs.listIsDirectory { return lhs.listIsDirectory }
        let ascending = spec.direction == .ascending
        switch spec.field {
        case .name:
            return orderedNames(lhs, rhs, ascending: ascending)
        case .size:
            return orderedOptional(lhs.listContentLength, rhs.listContentLength, ascending: ascending) {
                orderedNames(lhs, rhs, ascending: true)
            }
        case .modifiedDate:
            return orderedOptional(lhs.listModifiedDate, rhs.listModifiedDate, ascending: ascending) {
                orderedNames(lhs, rhs, ascending: true)
            }
        case .type:
            // 目录优先在入口统一处理；方向只影响非目录之间的类型先后与同类型名称。
            let lhsRank = kindRank(lhs.listKind)
            let rhsRank = kindRank(rhs.listKind)
            if lhsRank != rhsRank { return ascending ? lhsRank < rhsRank : lhsRank > rhsRank }
            return orderedNames(lhs, rhs, ascending: ascending)
        }
    }

    private static func kindRank(_ kind: RemoteEntryKind) -> Int {
        switch kind {
        case .directory: return 0
        case .audio: return 1
        case .other: return 2
        }
    }

    private static func orderedNames<T: RemoteEntryListable>(_ lhs: T, _ rhs: T, ascending: Bool) -> Bool {
        let order = lhs.listDisplayName.localizedStandardCompare(rhs.listDisplayName)
        if order == .orderedSame { return lhs.listTieBreakID < rhs.listTieBreakID }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }

    private static func orderedOptional<T: Comparable>(
        _ lhs: T?,
        _ rhs: T?,
        ascending: Bool,
        tieBreak: () -> Bool
    ) -> Bool {
        switch (lhs, rhs) {
        case let (left?, right?) where left != right:
            return ascending ? left < right : left > right
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return tieBreak()
        }
    }
}

// MARK: - 共享菜单判据（协议无关唯一入口）

/// 条目相对于「入库目录 + 曲库行」的状态。
enum RemoteLibraryEntryState: Equatable, Sendable {
    /// 未启用入库，或条目不在入库根目录内。
    case unavailable
    /// 在入库根目录内，但曲库里还没有对应行（未扫描 / 扫描未完成）。
    case indexedNotInDatabase
    /// 在入库根目录内且曲库命中（可复用本地曲库菜单）。
    case installed
}

/// 协议适配层提供的菜单能力集（行为判据只看能力，不写协议分支）。
struct RemoteEntryCapabilities: Equatable, Sendable {
    var supportsScrape = false
    var showsLibraryHint = false
    var supportsOpenMenu = false
}

enum RemoteLibraryEntryMembership {
    static func state(
        libraryRoot: String,
        remotePath: String,
        hasLibraryTrack: Bool
    ) -> RemoteLibraryEntryState {
        guard let root = WebDAVLibraryRoot.normalize(libraryRoot), !root.isEmpty,
              WebDAVLibraryRoot.contains(remotePath: remotePath, root: root) else {
            return .unavailable
        }
        return hasLibraryTrack ? .installed : .indexedNotInDatabase
    }
}

/// 条目可用菜单动作（audio 菜单用；协议差异由 capabilities 表达）。
enum RemoteLibraryEntryAction: String, CaseIterable, Sendable {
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

enum RemoteLibraryEntryMenuPolicy {
    static func actions(
        for state: RemoteLibraryEntryState,
        capabilities: RemoteEntryCapabilities
    ) -> Set<RemoteLibraryEntryAction> {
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
            var actions: Set<RemoteLibraryEntryAction> = [.play, .playNext]
            if capabilities.supportsScrape {
                actions.insert(.scrape)
            }
            return actions
        }
    }

    /// 未入库（含根外 / 未启用）时是否给出「先设为入库目录」提示。
    static func showsLibraryHint(
        for state: RemoteLibraryEntryState,
        capabilities: RemoteEntryCapabilities
    ) -> Bool {
        capabilities.showsLibraryHint && state != .installed
    }
}

// MARK: - 视图模式

enum RemoteEntryViewMode: String, CaseIterable, Sendable {
    case list
    case grid
}
