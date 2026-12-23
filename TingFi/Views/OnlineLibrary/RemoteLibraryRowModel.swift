//
//  RemoteLibraryRowModel.swift
//  TingFi
//
//  网络曲库浏览页统一行模型 + 协议适配层（2026-12-23，补充 3 收口）。
//  - 共享 UI/菜单只消费 RemoteLibraryRowModel，不出现协议分支；
//  - SMB / WebDAV 各自只提供数据（行模型 / 能力集 / 入库状态），行为判据在
//    RemoteLibraryEntryMenuPolicy（RemoteEntryListModel.swift）唯一实现。
//

import Foundation

/// 行内下载状态（统一 SMB errorMessage 与 WebDAV errorKey 文案）。
struct RemoteLibraryDownloadState: Equatable, Sendable {
    let isDownloading: Bool
    let downloadedBytes: Int64
    let totalBytes: Int64?
    let errorText: String?
}

/// 共享行模型：macOS 表格列 / iOS 列表行 / 网格单元格的唯一输入。
struct RemoteLibraryRowModel: Identifiable {
    let id: String
    let kind: RemoteEntryKind
    let displayName: String
    let title: String
    let artistName: String?
    let albumTitle: String?
    let durationMs: Int?
    let track: Track?
    let menuState: RemoteLibraryEntryState
    let capabilities: RemoteEntryCapabilities
    let download: RemoteLibraryDownloadState?
}

extension RemoteLibraryRowModel {
    /// 该行是否有右键/长按菜单（目录按能力集决定；其它文件无菜单）。
    var hasMenu: Bool {
        switch kind {
        case .audio: return true
        case .directory: return capabilities.supportsOpenMenu
        case .other: return false
        }
    }
}

// MARK: - SMB 适配层

extension SMBBrowserModel {
    func remoteMenuState(for entry: SMBEntry) -> RemoteLibraryEntryState {
        guard SMBLibraryPlan.contains(remotePath: remotePath(for: entry), server: server) else {
            return .unavailable
        }
        return libraryTrack(for: entry) != nil ? .installed : .indexedNotInDatabase
    }

    func remoteRow(for entry: SMBEntry) -> RemoteLibraryRowModel {
        let library = libraryTrack(for: entry)
        let isAudio = entry.kind == .audio
        let displayTrack: Track? = isAudio
            ? (library ?? RemoteLibraryDisplayTrack.smbTrack(
                entry: entry,
                server: server,
                directory: currentPath,
                baseURL: baseURL
            ))
            : nil
        let download: RemoteLibraryDownloadState?
        if let state = rowState(for: entry), state.isDownloading || state.errorMessage != nil {
            download = RemoteLibraryDownloadState(
                isDownloading: state.isDownloading,
                downloadedBytes: state.downloadedBytes,
                totalBytes: state.totalBytes,
                errorText: state.errorMessage
            )
        } else {
            download = nil
        }
        return RemoteLibraryRowModel(
            id: entry.id,
            kind: entry.kind,
            displayName: entry.name,
            title: isAudio
                ? RemoteLibraryDisplayMetadata.title(for: library, fallbackName: entry.name)
                : entry.name,
            artistName: isAudio ? RemoteLibraryDisplayMetadata.artistName(for: library) : nil,
            albumTitle: isAudio ? RemoteLibraryDisplayMetadata.albumTitle(for: library) : nil,
            durationMs: isAudio ? library?.durationMs : nil,
            track: displayTrack,
            menuState: remoteMenuState(for: entry),
            capabilities: SMBRemoteLibraryCapabilities.entry,
            download: download
        )
    }
}

// MARK: - WebDAV 适配层

extension WebDAVBrowserModel {
    func remoteRow(for entry: WebDAVEntry, cacheRoot: URL) -> RemoteLibraryRowModel {
        let library = libraryTrack(for: entry)
        let isAudio = entry.kind == .audio
        let displayTrack: Track? = isAudio
            ? (library ?? RemoteLibraryDisplayTrack.webDAVTrack(
                entry: entry,
                server: server,
                directory: currentPath,
                baseURL: try? WebDAVPath.normalizeBaseURL(server.serverURL),
                cacheRoot: cacheRoot
            ))
            : nil
        let download: RemoteLibraryDownloadState?
        if let state = rowState(for: entry), state.isDownloading || state.errorKey != nil {
            download = RemoteLibraryDownloadState(
                isDownloading: state.isDownloading,
                downloadedBytes: state.downloadedBytes,
                totalBytes: state.totalBytes,
                errorText: state.errorKey.map(WebDAVStrings.message(for:))
            )
        } else {
            download = nil
        }
        return RemoteLibraryRowModel(
            id: entry.id,
            kind: entry.kind,
            displayName: entry.displayName,
            title: isAudio
                ? RemoteLibraryDisplayMetadata.title(for: library, fallbackName: entry.displayName)
                : entry.displayName,
            artistName: isAudio ? RemoteLibraryDisplayMetadata.artistName(for: library) : nil,
            albumTitle: isAudio ? RemoteLibraryDisplayMetadata.albumTitle(for: library) : nil,
            durationMs: isAudio ? library?.durationMs : nil,
            track: displayTrack,
            menuState: libraryState(for: entry),
            capabilities: WebDAVRemoteLibraryCapabilities.entry,
            download: download
        )
    }
}
