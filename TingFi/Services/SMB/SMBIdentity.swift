//
//  SMBIdentity.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 · 浏览身份 / 缓存路径纯逻辑（2026-12-22）。
//
//  口径：
//  - 复用 WebDAVCacheLayout（hostComponent / remotePathHash / relativePath），不另造 hash。
//  - 缓存 remotePath 带 share 前缀（<share>[/<目录>]/<文件名>），同一主机不同共享互不冲突。
//  - baseURL 显式带端口（smb://host:port），避免 WebDAVCacheLayout 默认端口 80 的歧义。
//  - stableID = smb:<host-port>:<sha256(remotePath)>；与 WebDAV 的 webdav:<host-port>:<hash> 分开。
//  - 本文件不 import AMSMB2，可被 TingFiMacTests 直接编译做纯逻辑测试。
//

import Foundation

enum SMBIdentity {
    // MARK: - 地址 / baseURL

    /// smb://host:port（端口显式带入，缓存 hostComponent 才会得到 host-port）。
    static func baseURL(host: String, port: Int) -> URL? {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        components.port = port
        return components.url
    }

    static func baseURL(for server: SMBServer) -> URL? {
        let host = (try? SMBAddress.normalizeHost(server.host)) ?? server.host
        return baseURL(host: host, port: server.port)
    }

    static func baseURL(for configuration: SMBConnectionConfiguration) -> URL? {
        baseURL(host: configuration.host, port: configuration.port)
    }

    // MARK: - 路径（相对共享根 / 带 share 前缀的缓存 remotePath）

    /// 相对共享根的明文路径：目录 + 文件名（与 SMBClient 的 path 参数同口径）。
    static func smbPath(directory: String, name: String = "") -> String {
        let normalizedDirectory = (try? SMBAddress.normalizedRelativePath(directory)) ?? ""
        let normalizedName = (try? SMBAddress.normalizedRelativePath(name)) ?? ""
        switch (normalizedDirectory.isEmpty, normalizedName.isEmpty) {
        case (true, true): return ""
        case (true, false): return normalizedName
        case (false, true): return normalizedDirectory
        case (false, false): return "\(normalizedDirectory)/\(normalizedName)"
        }
    }

    /// 带共享名前缀的目录 remotePath（目录空时就是 share 本身）。
    static func directoryRemotePath(share: String, directory: String) -> String {
        let normalizedShare = (try? SMBShareName.normalized(share))
            ?? share.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = smbPath(directory: directory)
        return path.isEmpty ? normalizedShare : "\(normalizedShare)/\(path)"
    }

    /// 带共享名前缀的条目 remotePath（缓存键 / stableID 共用；同一主机不同共享隔离）。
    static func entryRemotePath(share: String, directory: String, name: String) -> String {
        let directoryPath = directoryRemotePath(share: share, directory: directory)
        let fileName = smbPath(directory: "", name: name)
        return fileName.isEmpty ? directoryPath : "\(directoryPath)/\(fileName)"
    }

    /// 带共享名前缀的 remotePath → 相对共享根的明文路径（SMBClient 参数口径）。
    /// 前缀不匹配 / 空 → nil；共享根本身 → ""。
    static func shareRelativePath(share: String, remotePath: String) -> String? {
        let normalizedShare = (try? SMBShareName.normalized(share))
            ?? share.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRemote = WebDAVCacheLayout.normalize(remotePath)
        if normalizedRemote == normalizedShare { return "" }
        let prefix = normalizedShare + "/"
        guard !normalizedShare.isEmpty, normalizedRemote.hasPrefix(prefix) else { return nil }
        return String(normalizedRemote.dropFirst(prefix.count))
    }

    // MARK: - 身份

    static func stableID(baseURL: URL, remotePath: String) -> String {
        stableID(hostComponent: WebDAVCacheLayout.hostComponent(baseURL: baseURL), remotePath: remotePath)
    }

    static func stableID(hostComponent: String, remotePath: String) -> String {
        "smb:\(hostComponent):\(WebDAVCacheLayout.remotePathHash(remotePath))"
    }

    static func stableID(share: String, directory: String, name: String, baseURL: URL) -> String {
        stableID(
            baseURL: baseURL,
            remotePath: entryRemotePath(share: share, directory: directory, name: name)
        )
    }

    /// 改名后的 old→new stableId 映射；remotePath 未变（hash 相同）→ nil。
    static func renameRemapping(
        baseURL: URL,
        oldRemotePath: String,
        newRemotePath: String
    ) -> (old: String, new: String)? {
        let host = WebDAVCacheLayout.hostComponent(baseURL: baseURL)
        let oldID = stableID(hostComponent: host, remotePath: oldRemotePath)
        let newID = stableID(hostComponent: host, remotePath: newRemotePath)
        guard oldID != newID else { return nil }
        return (oldID, newID)
    }

    // MARK: - 条目 → Track

    /// SMBEntry → Track（复用 WebDAVPlayback 唯一工厂：标题去扩展名、path=本地缓存 URL、duration nil）。
    /// 同时传入 `server` + `remotePath` 时写入网络身份（source=smb / smbServerId / remotePath）：
    /// 该 Track 走与入库行相同的 SMBTrackLocator 解析链（缓存命中直接播，未命中下载）。
    static func makeTrack(
        entry: SMBEntry,
        stableID: String,
        fileURL: URL,
        server: SMBServer? = nil,
        remotePath: String? = nil
    ) -> Track {
        var track = WebDAVPlayback.makeTrack(
            displayName: entry.name,
            stableID: stableID,
            fileURL: fileURL,
            fileSize: entry.size
        )
        if let server, let remotePath {
            track.source = TrackSource.smb.rawValue
            track.smbServerId = server.id.uuidString
            track.remotePath = remotePath
        }
        return track
    }
}

// MARK: - 浏览页播放队列（纯逻辑）

/// SMB 浏览页队列口径（与 WebDAV `audioQueue()` 对齐）：当前目录全部音频，顺序 = entries 顺序；
/// 每个队列 Track 都带网络身份（缓存路径 + source=smb / smbServerId / remotePath），
/// 未下载的曲目在切歌时由 SMBTrackLocator 现下（而不是把缓存路径当本地文件直接播）。
enum SMBBrowserQueue {
    /// 目录列表里的可播放音频（非目录 + 扩展名白名单；保留 entries 原顺序）。
    static func audioEntries(in entries: [SMBEntry]) -> [SMBEntry] {
        entries.filter { WebDAVPath.isPlayableAudio(name: $0.name, isDirectory: $0.isDirectory) }
    }

    /// 当前目录音频 → 队列 Track（稳定身份 / 缓存目标路径 / 网络身份均走 SMBIdentity 唯一实现）。
    static func queueTracks(
        entries: [SMBEntry],
        server: SMBServer,
        directory: String,
        baseURL: URL,
        cacheRoot: URL
    ) -> [Track] {
        audioEntries(in: entries).map { entry in
            let remote = SMBIdentity.entryRemotePath(share: server.share, directory: directory, name: entry.name)
            let stableID = SMBIdentity.stableID(baseURL: baseURL, remotePath: remote)
            let cacheURL = WebDAVCacheLayout.fileURL(root: cacheRoot, baseURL: baseURL, remotePath: remote)
            return SMBIdentity.makeTrack(
                entry: entry,
                stableID: stableID,
                fileURL: cacheURL,
                server: server,
                remotePath: remote
            )
        }
    }

    /// 确保当前曲目在队列里：按 stableId 命中则原样返回；不在 entries 中时插到队首
    /// （QueueReplacePlan 以 stableId 定位当前下标 → 队首 = 当前曲，下一首从目录第一首开始）。
    static func queue(including current: Track, in queue: [Track]) -> [Track] {
        guard !queue.contains(where: { $0.stableId == current.stableId }) else { return queue }
        return [current] + queue
    }

    /// 预取目标（除当前曲外的全部音频；顺序 = entries 顺序）。
    struct PrefetchItem: Equatable, Sendable {
        let cacheRemotePath: String
        let smbRemotePath: String
        let size: Int64?
    }

    static func prefetchItems(
        entries: [SMBEntry],
        server: SMBServer,
        directory: String,
        excludingRemotePath: String
    ) -> [PrefetchItem] {
        audioEntries(in: entries).compactMap { entry in
            let remote = SMBIdentity.entryRemotePath(share: server.share, directory: directory, name: entry.name)
            guard remote != excludingRemotePath else { return nil }
            return PrefetchItem(
                cacheRemotePath: remote,
                smbRemotePath: SMBIdentity.smbPath(directory: directory, name: entry.name),
                size: entry.size
            )
        }
    }
}
