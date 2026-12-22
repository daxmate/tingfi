//
//  WebDAVLibraryIndexer.swift
//  TingFi
//
//  WebDAV 曲目入库扫描器（2026-12-22）：对已配置 libraryRootPath 的服务器递归遍历
//  （PROPFIND Depth:1 逐目录），音频文件按 WebDAVPath.isPlayableAudio 过滤（扩展名
//  白名单唯一事实源 = LibraryAudioFormats.allSupported），按远端 size + lastModified
//  做增量（新增 / 变更 / 删除），写入与本地同一 track 表（source = webdav）。
//
//  口径：
//  - 扫描是「先全量收集远端列表 → 纯计划 → 一次性落库」：中途网络失败不会留下半套库。
//  - 取消：Task.checkCancellation 每目录 / 每文件检查；CancellationError 原样透传。
//  - 删除：远端已消失的行沿用本地删除口径（deleteTrack，连带清引用表；保守假设见报告）。
//  - 不轮询：由明确入口触发（网络曲库打开 / 手动刷新 / 设置页刷新）。
//

import Foundation

/// 目录列举能力（生产 = WebDAVClient actor；测试注入 mock）。
protocol WebDAVLibraryListing: Sendable {
    func list(path: String) async throws -> [WebDAVEntry]
}

extension WebDAVClient: WebDAVLibraryListing {}

struct WebDAVLibraryScanProgress: Equatable, Sendable {
    let directoriesVisited: Int
    let filesFound: Int
    let currentPath: String
}

struct WebDAVLibraryScanSummary: Equatable, Sendable {
    var directoriesVisited = 0
    var filesFound = 0
    var inserted = 0
    var updated = 0
    var deleted = 0
}

struct WebDAVLibraryIndexer: Sendable {
    let server: WebDAVServer
    let client: any WebDAVLibraryListing
    let database: DatabaseManager
    let baseURL: URL
    let hostComponent: String

    init(
        server: WebDAVServer,
        baseURL: URL,
        client: any WebDAVLibraryListing,
        database: DatabaseManager = .shared
    ) {
        self.server = server
        self.baseURL = baseURL
        self.client = client
        self.database = database
        hostComponent = WebDAVCacheLayout.hostComponent(baseURL: baseURL)
    }

    func scan(
        progress: @escaping @Sendable (WebDAVLibraryScanProgress) -> Void = { _ in }
    ) async throws -> WebDAVLibraryScanSummary {
        var summary = WebDAVLibraryScanSummary()
        guard let root = WebDAVLibraryRoot.normalize(server.libraryRootPath), !root.isEmpty else {
            return summary
        }

        var pendingDirectories: [String] = [root]
        var visited: Set<String> = []
        var remoteFiles: [WebDAVLibraryRemoteFile] = []

        while let directory = pendingDirectories.popLast() {
            try Task.checkCancellation()
            let normalizedDirectory = WebDAVCacheLayout.normalize(directory)
            guard visited.insert(normalizedDirectory).inserted else { continue }
            let entries = try await client.list(path: normalizedDirectory)
            try Task.checkCancellation()
            summary.directoriesVisited += 1
            for entry in entries {
                let remotePath = WebDAVPath.remotePath(
                    for: entry,
                    basePath: baseURL.path,
                    currentPath: normalizedDirectory
                )
                let normalizedPath = WebDAVCacheLayout.normalize(remotePath)
                guard WebDAVLibraryRoot.contains(remotePath: normalizedPath, root: root) else { continue }
                if entry.isDirectory {
                    if normalizedPath != normalizedDirectory {
                        pendingDirectories.append(normalizedPath)
                    }
                    continue
                }
                guard WebDAVPath.isPlayableAudio(name: entry.displayName, isDirectory: false) else { continue }
                remoteFiles.append(
                    WebDAVLibraryRemoteFile(
                        remotePath: normalizedPath,
                        size: entry.contentLength,
                        lastModified: entry.lastModified
                    )
                )
                summary.filesFound += 1
                progress(
                    WebDAVLibraryScanProgress(
                        directoriesVisited: summary.directoriesVisited,
                        filesFound: summary.filesFound,
                        currentPath: normalizedPath
                    )
                )
            }
        }

        try Task.checkCancellation()
        let existing = try database.webDAVLibraryRows(serverID: server.id.uuidString).compactMap { row -> WebDAVLibraryExistingRow? in
            let remotePath = row.remotePath ?? (row.isWebDAV ? row.path : nil)
            guard let remotePath, !remotePath.isEmpty else { return nil }
            return WebDAVLibraryExistingRow(
                stableId: row.stableId,
                remotePath: remotePath,
                size: row.fileSize,
                modificationDateMicros: row.modificationDate
            )
        }
        let changes = WebDAVLibraryIncrementalPlan.plan(
            remote: remoteFiles,
            existing: existing,
            root: root
        )
        let report = try database.applyWebDAVLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: hostComponent,
            changes: changes
        )
        summary.inserted = report.inserted
        summary.updated = report.updated
        summary.deleted = report.deleted
        return summary
    }
}
