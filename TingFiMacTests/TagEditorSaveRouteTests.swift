//
//  TagEditorSaveRouteTests.swift
//  TingFiMacTests
//
//  网络曲库 · 主曲库编辑保存分流纯逻辑单测（2026-12-22）。
//  TingFiMacTests 直接编译纯逻辑源（无 @testable import）。
//

import Foundation
import Testing

struct TagEditorSaveRouteTests {
    private func makeTrack(
        source: String,
        stableId: String,
        remotePath: String? = nil,
        path: String? = nil,
        webdavServerId: String? = nil,
        smbServerId: String? = nil
    ) throws -> Track {
        var json: [String: Any] = [
            "stable_id": stableId,
            "title": "Song",
            "path": path ?? remotePath ?? "",
            "has_embedded_art": false,
            "source": source,
        ]
        if let remotePath { json["remote_path"] = remotePath }
        if let webdavServerId { json["webdav_server_id"] = webdavServerId }
        if let smbServerId { json["smb_server_id"] = smbServerId }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Track.self, from: data)
    }

    private func makeWebDAVServer(
        host: String = "nas.local",
        port: Int = 8081,
        path: String = "/dav"
    ) -> (WebDAVServer, URL) {
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "http://\(host):\(port)\(path)",
            username: "u",
            allowInsecureHTTP: true
        )
        let base = try! WebDAVPath.normalizeBaseURL(server.serverURL)
        return (server, base)
    }

    private func makeSMBServer(
        host: String = "xnas.local",
        port: Int = 445,
        share: String = "Public"
    ) -> (SMBServer, URL) {
        let server = SMBServer(
            displayName: "XNAS",
            host: host,
            port: port,
            share: share,
            username: "u"
        )
        let base = SMBIdentity.baseURL(for: server)!
        return (server, base)
    }

    @Test("本地曲目：始终 local（不因 stableId/path 形状改变）")
    func localTrackRoutesLocal() throws {
        let track = try makeTrack(source: "local", stableId: "whatever", path: "/Music/a.mp3")
        let route = TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: .empty,
            smbSettings: .empty
        )
        #expect(route == .local)
    }

    @Test("未知来源：unsupported(.unsupportedSource)（fail-closed）")
    func unknownSourceUnsupported() throws {
        let track = try makeTrack(source: "ftp", stableId: "ftp:x:y", path: "a.mp3")
        let route = TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: .empty,
            smbSettings: .empty
        )
        #expect(route == .unsupported(.unsupportedSource))
    }

    @Test("WebDAV：stableId host 段匹配服务器 → webdav(server, baseURL, normalized remotePath)")
    func webdavRoutesToMatchingServer() throws {
        let (server, base) = makeWebDAVServer()
        let remote = "/music/album/a.mp3"
        let stable = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: "music/album/a.mp3")
        let track = try makeTrack(
            source: "webdav",
            stableId: stable,
            remotePath: remote,
            path: remote,
            webdavServerId: server.id.uuidString
        )
        let route = TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: WebDAVSettings(servers: [server]),
            smbSettings: .empty
        )
        guard case .webdav(let target) = route else {
            Issue.record("expected .webdav, got \(route)")
            return
        }
        #expect(target.server == server)
        #expect(target.baseURL == base)
        #expect(target.remotePath == "music/album/a.mp3")
    }

    @Test("WebDAV：设置里无 host 匹配服务器 → missingServer")
    func webdavMissingServerFailsClosed() throws {
        let (other, _) = makeWebDAVServer(host: "other.local", port: 9000, path: "/dav")
        let (server, base) = makeWebDAVServer()
        let remote = "music/a.mp3"
        let stable = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote)
        let track = try makeTrack(source: "webdav", stableId: stable, remotePath: remote)
        let route = TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: WebDAVSettings(servers: [other]),
            smbSettings: .empty
        )
        #expect(route == .unsupported(.missingServer))
        #expect(server.id != other.id)
    }

    @Test("WebDAV：同 host 多服务器且无 serverId 消歧 → missingServer")
    func webdavAmbiguousServersFailClosed() throws {
        let (first, base) = makeWebDAVServer()
        let second = WebDAVServer(
            displayName: "NAS 2",
            serverURL: first.serverURL,
            username: "u2",
            allowInsecureHTTP: true
        )
        let remote = "music/a.mp3"
        let stable = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote)
        let track = try makeTrack(source: "webdav", stableId: stable, remotePath: remote)
        let route = TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: WebDAVSettings(servers: [first, second]),
            smbSettings: .empty
        )
        #expect(route == .unsupported(.missingServer))
    }

    @Test("WebDAV：stableId 非法 / 远端路径为空 → 对应 unsupported")
    func webdavInvalidIdentityAndPath() throws {
        let (server, _) = makeWebDAVServer()
        let settings = WebDAVSettings(servers: [server])
        let badStable = try makeTrack(source: "webdav", stableId: "webdav:no-hash", remotePath: "music/a.mp3")
        #expect(TagEditorSaveRouteResolver.resolve(
            track: badStable,
            webDAVSettings: settings,
            smbSettings: .empty
        ) == .unsupported(.invalidStableID))

        let (_, base) = makeWebDAVServer()
        let stable = WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: "music/a.mp3")
        let emptyPath = try makeTrack(source: "webdav", stableId: stable, remotePath: "", path: "")
        #expect(TagEditorSaveRouteResolver.resolve(
            track: emptyPath,
            webDAVSettings: settings,
            smbSettings: .empty
        ) == .unsupported(.invalidRemotePath))
    }

    @Test("SMB：stableId host 段匹配 + share 前缀 → smb(server, smbPath)")
    func smbRoutesToMatchingServer() throws {
        let (server, base) = makeSMBServer()
        let remote = "Public/musics/album/a.mp3"
        let stable = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        let track = try makeTrack(
            source: "smb",
            stableId: stable,
            remotePath: remote,
            path: remote,
            smbServerId: server.id.uuidString
        )
        let route = TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: .empty,
            smbSettings: SMBSettings(servers: [server])
        )
        guard case .smb(let target) = route else {
            Issue.record("expected .smb, got \(route)")
            return
        }
        #expect(target.server == server)
        #expect(target.baseURL == base)
        #expect(target.remotePath == remote)
        #expect(target.smbPath == "musics/album/a.mp3")
    }

    @Test("SMB：无反解 share 前缀 → invalidRemotePath；无服务器 → missingServer")
    func smbFailClosedCases() throws {
        let (server, base) = makeSMBServer()
        let settings = SMBSettings(servers: [server])
        let wrongShareRemote = "Other/musics/a.mp3"
        let stable = SMBIdentity.stableID(baseURL: base, remotePath: wrongShareRemote)
        let track = try makeTrack(
            source: "smb",
            stableId: stable,
            remotePath: wrongShareRemote,
            smbServerId: server.id.uuidString
        )
        #expect(TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: .empty,
            smbSettings: settings
        ) == .unsupported(.invalidRemotePath))
        #expect(TagEditorSaveRouteResolver.resolve(
            track: track,
            webDAVSettings: .empty,
            smbSettings: .empty
        ) == .unsupported(.missingServer))
    }
}
