//
//  SMBLibraryPlan.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-4 · 曲库入库纯逻辑（2026-12-22）。
//
//  口径：
//  - 入库根 = SMBServer.rootPath（相对共享根）；空 = 未启用入库（只浏览）。
//  - 根前缀必带 share 前缀（SMBIdentity.directoryRemotePath 唯一实现）；范围判定与
//    增量计划直接复用 WebDAVLibraryRoot / WebDAVLibraryIncrementalPlan，不另造第二套。
//  - 远端身份沿用 SMBIdentity.stableID（smb:<host-port>:<sha256(remotePath)>）。
//  - 本文件不 import AMSMB2 / GRDB，可进 TingFiMacTests 做纯逻辑测试。
//

import Foundation

enum SMBLibraryPlan {
    /// 规范化后的入库根（相对共享根）；空 = 未启用。
    static func normalizedRootPath(_ raw: String) -> String {
        WebDAVLibraryRoot.normalizedForStorage(raw)
    }

    /// 该服务器是否启用入库（rootPath 非空且合法）。
    static func isEnabled(_ server: SMBServer) -> Bool {
        !normalizedRootPath(server.rootPath).isEmpty
    }

    /// 带 share 前缀的入库根前缀（增量计划 / 包含判定入参）；未启用 → nil。
    static func rootPrefix(for server: SMBServer) -> String? {
        let root = normalizedRootPath(server.rootPath)
        guard !root.isEmpty else { return nil }
        return WebDAVCacheLayout.normalize(
            SMBIdentity.directoryRemotePath(share: server.share, directory: root)
        )
    }

    /// 该远端路径（带 share 前缀）是否落在本服务器入库根内。
    static func contains(remotePath: String, server: SMBServer) -> Bool {
        guard let root = rootPrefix(for: server) else { return false }
        return WebDAVLibraryRoot.contains(remotePath: remotePath, root: root)
    }

    /// 远端曲目稳定身份（复用 SMBIdentity.stableID 唯一实现）；地址非法 → nil。
    static func stableID(server: SMBServer, remotePath: String) -> String? {
        guard let baseURL = SMBIdentity.baseURL(for: server) else { return nil }
        return SMBIdentity.stableID(baseURL: baseURL, remotePath: remotePath)
    }

    /// 条目 → 增量计划输入（目录 / 非可播放音频 → nil）。
    /// remotePath 带 share 前缀（与浏览页缓存键 / stableId 同口径）。
    static func remoteFile(for entry: SMBEntry, directory: String, server: SMBServer) -> WebDAVLibraryRemoteFile? {
        guard !entry.isDirectory, WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false) else {
            return nil
        }
        let remotePath = WebDAVCacheLayout.normalize(
            SMBIdentity.entryRemotePath(share: server.share, directory: directory, name: entry.name)
        )
        guard !remotePath.isEmpty else { return nil }
        return WebDAVLibraryRemoteFile(
            remotePath: remotePath,
            size: entry.size,
            lastModified: entry.modifiedDate
        )
    }
}
