//
//  TagEditorSaveRoute.swift
//  TingFi
//
//  网络曲库 · 主曲库「编辑标签 / 刮削」保存分流纯逻辑（2026-12-22）。
//
//  唯一分流入口：本地 → local（原 TagWriterService 路径不变）；
//  WebDAV → 匹配 WebDAVSettings 服务器 + 缓存写回；SMB → 匹配 SMBSettings 服务器 + SMB 写回；
//  解析不出 / 身份非法 / 数据缺失 → unsupported（fail-closed，视图层只按本结果分派，不再散落判断）。
//
//  服务器匹配以 track.stableId 的 host 段（webdav:<host-port>:<hash> / smb:<host-port>:<hash>）
//  为准，优先用行上的 serverId 在 host 候选中消歧；多候选无法消歧时 fail-closed。
//

import Foundation

struct WebDAVTagWriteBackTarget: Equatable, Sendable {
    let server: WebDAVServer
    let baseURL: URL
    /// 相对服务器 base 的规范远端路径（缓存键口径）。
    let remotePath: String
}

struct SMBTagWriteBackTarget: Equatable, Sendable {
    let server: SMBServer
    let baseURL: URL
    /// 带 share 前缀的规范远端路径（缓存键 / stableId 口径）。
    let remotePath: String
    /// 相对共享根的明文路径（SMBClient 参数口径）。
    let smbPath: String
}

enum TagEditorSaveRouteFailure: Equatable, Sendable {
    /// source 既不是 local 也不是受支持的网络来源。
    case unsupportedSource
    /// 网络行缺少合法 stableId（解析不出 host 段）。
    case invalidStableID
    /// 设置里找不到对应服务器（或 host 候选无法消歧）。
    case missingServer
    /// 远端路径为空 / 不符合该服务器共享口径。
    case invalidRemotePath
}

enum TagEditorSaveRoute: Equatable, Sendable {
    case local
    case webdav(WebDAVTagWriteBackTarget)
    case smb(SMBTagWriteBackTarget)
    case unsupported(TagEditorSaveRouteFailure)
}

enum TagEditorSaveRouteResolver {
    /// 生产入口：现读设置。
    static func resolve(track: Track) -> TagEditorSaveRoute {
        resolve(
            track: track,
            webDAVSettings: WebDAVSettingsStore().load(),
            smbSettings: SMBSettingsStore().load()
        )
    }

    /// 纯函数入口（测试注入设置）。
    static func resolve(
        track: Track,
        webDAVSettings: WebDAVSettings,
        smbSettings: SMBSettings
    ) -> TagEditorSaveRoute {
        if TrackSourceRules.isWebDAV(source: track.source) {
            return resolveWebDAV(track: track, settings: webDAVSettings)
        }
        if TrackSourceRules.isSMB(source: track.source) {
            return resolveSMB(track: track, settings: smbSettings)
        }
        if track.source == TrackSource.local.rawValue {
            return .local
        }
        return .unsupported(.unsupportedSource)
    }

    /// stableId → host 段（仅接受 <prefix>:<host-port>:<64位hex> 形状）。
    static func hostComponent(fromStableID stableID: String, prefix: String) -> String? {
        let head = prefix + ":"
        guard stableID.hasPrefix(head) else { return nil }
        let rest = stableID.dropFirst(head.count)
        guard let lastColon = rest.lastIndex(of: ":") else { return nil }
        let host = rest[..<lastColon]
        let hash = rest[rest.index(after: lastColon)...]
        guard !host.isEmpty,
              hash.count == 64,
              hash.allSatisfy({ $0.isHexDigit })
        else { return nil }
        return String(host)
    }

    // MARK: - WebDAV

    private static func resolveWebDAV(track: Track, settings: WebDAVSettings) -> TagEditorSaveRoute {
        guard let host = hostComponent(fromStableID: track.stableId, prefix: "webdav") else {
            return .unsupported(.invalidStableID)
        }
        let rawRemote = track.remotePath ?? track.path
        let remotePath = WebDAVCacheLayout.normalize(rawRemote)
        guard !remotePath.isEmpty else { return .unsupported(.invalidRemotePath) }

        let candidates = settings.servers.compactMap { server -> (WebDAVServer, URL)? in
            guard let base = try? WebDAVPath.normalizeBaseURL(server.serverURL),
                  WebDAVCacheLayout.hostComponent(baseURL: base) == host
            else { return nil }
            return (server, base)
        }
        let chosen: (WebDAVServer, URL)?
        if let serverID = track.webdavServerId,
           let match = candidates.first(where: { $0.0.id.uuidString == serverID }) {
            chosen = match
        } else if candidates.count == 1 {
            chosen = candidates[0]
        } else {
            chosen = nil
        }
        guard let (server, baseURL) = chosen else {
            return .unsupported(.missingServer)
        }
        return .webdav(WebDAVTagWriteBackTarget(
            server: server,
            baseURL: baseURL,
            remotePath: remotePath
        ))
    }

    // MARK: - SMB

    private static func resolveSMB(track: Track, settings: SMBSettings) -> TagEditorSaveRoute {
        guard let host = hostComponent(fromStableID: track.stableId, prefix: "smb") else {
            return .unsupported(.invalidStableID)
        }
        let rawRemote = track.remotePath ?? track.path
        let remotePath = WebDAVCacheLayout.normalize(rawRemote)
        guard !remotePath.isEmpty else { return .unsupported(.invalidRemotePath) }

        let hostCandidates = settings.servers.compactMap { server -> (SMBServer, URL)? in
            guard let base = SMBIdentity.baseURL(for: server),
                  WebDAVCacheLayout.hostComponent(baseURL: base) == host
            else { return nil }
            return (server, base)
        }
        guard !hostCandidates.isEmpty else { return .unsupported(.missingServer) }

        // 同一 host 可配多条共享：优先按行上的 serverId，其次按 remotePath 的 share 前缀唯一匹配。
        let chosen: (SMBServer, URL)?
        if let serverID = track.smbServerId,
           let match = hostCandidates.first(where: { $0.0.id.uuidString == serverID }) {
            chosen = match
        } else {
            let shareMatches = hostCandidates.filter {
                SMBIdentity.shareRelativePath(share: $0.0.share, remotePath: remotePath) != nil
            }
            chosen = shareMatches.count == 1 ? shareMatches[0] : (hostCandidates.count == 1 ? hostCandidates[0] : nil)
        }
        guard let (server, baseURL) = chosen else {
            return .unsupported(.missingServer)
        }
        guard let smbPath = SMBIdentity.shareRelativePath(share: server.share, remotePath: remotePath),
              !smbPath.isEmpty
        else {
            return .unsupported(.invalidRemotePath)
        }
        return .smb(SMBTagWriteBackTarget(
            server: server,
            baseURL: baseURL,
            remotePath: remotePath,
            smbPath: smbPath
        ))
    }
}
