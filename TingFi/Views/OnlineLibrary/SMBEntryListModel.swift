//
//  SMBEntryListModel.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-3 · 浏览页列表纯逻辑适配（2026-12-22）。
//
//  为什么单独成文件而不是把 WebDAV 判据搬过来：WebDAVEntryListModel 的条目形状与入库 / 菜单策略
//  绑定 WebDAVEntry（href / displayName / contentLength），直接泛化会牵动 WebDAV 行为；
//  SMB-3 把可共享的筛选 / 排序 / 视图模式抽到 RemoteEntryListModel.swift（WebDAV 侧用 typealias 保持
//  原类型名与行为零变化），这里只保留 SMB 的适配（SMBEntry → 通用列表条目）与 SMB 右键/长按菜单判据，
//  不再复制第二套筛选 / 排序实现。
//

import Foundation

extension SMBEntry: RemoteEntryListable {
    var listDisplayName: String { name }
    /// SMB 目录内文件名唯一；同值排序用名称兜底，保证结果可重复。
    var listTieBreakID: String { name }
    var listIsDirectory: Bool { isDirectory }
    var listContentLength: Int64? { size }
    var listModifiedDate: Date? { modifiedDate }
    var listKind: RemoteEntryKind { kind }
}

extension SMBEntry {
    /// 目录优先；非目录按「可播放音频扩展名白名单唯一入口」判定音频，其余归其它文件。
    var kind: RemoteEntryKind {
        if isDirectory { return .directory }
        return WebDAVPath.isPlayableAudio(name: name, isDirectory: false) ? .audio : .other
    }
}

// MARK: - 菜单可用项（判据唯一入口）

/// SMB 浏览页条目菜单动作；本批不做收藏 / 歌单 / 刮削 / 入库 / 删除。
enum SMBEntryMenuAction: String, CaseIterable, Sendable {
    case play
    case playNext
    case open
}

enum SMBEntryMenuPolicy {
    static func actions(for entry: SMBEntry) -> Set<SMBEntryMenuAction> {
        switch entry.kind {
        case .directory:
            return [.open]
        case .audio:
            return [.play, .playNext]
        case .other:
            return []
        }
    }
}
