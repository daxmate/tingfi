//
//  SMBLibraryIndexer.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-4 · SMB 曲目入库扫描器（2026-12-22）。
//
//  镜像 WebDAVLibraryIndexer 口径：
//  - 从 server.rootPath（相对共享根）栈式逐目录递归；空 rootPath = 不入库、不扫。
//  - 音频过滤只用 WebDAVPath.isPlayableAudio；条目 → WebDAVLibraryRemoteFile（remotePath 带 share 前缀）。
//  - 归属判定与增量计划直接复用 WebDAVLibraryRoot / WebDAVLibraryIncrementalPlan（根 = 带 share 的根前缀）。
//  - 先全量收集远端列表 → 读现有行 → 一次 plan → 一次性落库（中途失败不留半套库）。
//  - 每目录 / 每文件 Task.checkCancellation；取消原样透传（CancellationError）。
//

import Foundation

/// SMB 目录列举能力（生产 = SMBClient actor；测试注入 mock）。
protocol SMBLibraryListing: Sendable {
    /// path 相对共享根（"" = 共享根），与浏览页 SMBBrowserModel.currentPath 同口径。
    func list(path: String) async throws -> [SMBEntry]
}

extension SMBClient: SMBLibraryListing {
    func list(path: String) async throws -> [SMBEntry] {
        try await listDirectory(path: path)
    }
}

typealias SMBLibraryScanProgress = WebDAVLibraryScanProgress
typealias SMBLibraryScanSummary = WebDAVLibraryScanSummary

struct SMBLibraryIndexer: Sendable {
    let server: SMBServer
    let client: any SMBLibraryListing
    let database: DatabaseManager

    init(
        server: SMBServer,
        client: any SMBLibraryListing,
        database: DatabaseManager = .shared
    ) {
        self.server = server
        self.client = client
        self.database = database
    }

    func scan(
        progress: @escaping @Sendable (SMBLibraryScanProgress) -> Void = { _ in }
    ) async throws -> SMBLibraryScanSummary {
        var summary = SMBLibraryScanSummary()
        let rootRelative = SMBLibraryPlan.normalizedRootPath(server.rootPath)
        guard !rootRelative.isEmpty, let rootPrefix = SMBLibraryPlan.rootPrefix(for: server) else {
            return summary
        }
        guard let baseURL = SMBIdentity.baseURL(for: server) else {
            throw SMBError.invalidAddress
        }

        var pendingDirectories: [String] = [rootRelative]
        var visited: Set<String> = []
        var remoteFiles: [WebDAVLibraryRemoteFile] = []

        while let directory = pendingDirectories.popLast() {
            try Task.checkCancellation()
            guard visited.insert(directory).inserted else { continue }
            let entries: [SMBEntry]
            do {
                entries = try await client.list(path: directory)
            } catch let smbError as SMBError where smbError == .cancelled {
                throw CancellationError()
            }
            try Task.checkCancellation()
            summary.directoriesVisited += 1
            for entry in entries {
                try Task.checkCancellation()
                let child = SMBIdentity.smbPath(directory: directory, name: entry.name)
                if entry.isDirectory {
                    if !child.isEmpty, child != directory {
                        pendingDirectories.append(child)
                    }
                    continue
                }
                guard let file = SMBLibraryPlan.remoteFile(for: entry, directory: directory, server: server) else {
                    continue
                }
                guard SMBLibraryPlan.contains(remotePath: file.remotePath, server: server) else { continue }
                remoteFiles.append(file)
                summary.filesFound += 1
                progress(
                    SMBLibraryScanProgress(
                        directoriesVisited: summary.directoriesVisited,
                        filesFound: summary.filesFound,
                        currentPath: file.remotePath
                    )
                )
            }
        }

        try Task.checkCancellation()
        let existing = try database.smbLibraryRows(serverID: server.id.uuidString).compactMap { row -> WebDAVLibraryExistingRow? in
            let remotePath = row.remotePath ?? (row.isSMB ? row.path : nil)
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
            root: rootPrefix
        )
        let report = try database.applySMBLibraryChanges(
            serverID: server.id.uuidString,
            hostComponent: WebDAVCacheLayout.hostComponent(baseURL: baseURL),
            changes: changes
        )
        summary.inserted = report.inserted
        summary.updated = report.updated
        summary.deleted = report.deleted
        return summary
    }
}
