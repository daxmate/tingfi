//
//  SMBBrowseTests.swift
//  TingFiMacTests
//
//  网络曲库 SMB 批次 SMB-2 · 浏览身份 / 缓存布局 / Track 适配纯逻辑防回归（2026-12-22）。
//
//  TingFiMacTests 直接编译 SMBIdentity.swift / WebDAVPlayback.swift 等源（无 @testable import）。
//  覆盖：
//  ① baseURL 显式端口 + host 规范化；stableID 格式 / 稳定性 / 不同共享·端口不同 id
//  ② 路径规范化（空段 / . / 首尾斜杠 / NFC）；share 前缀缓存 remotePath
//  ③ 缓存根 Caches/SMB；复用 WebDAVCacheStore 时同主机不同共享互不命中
//  ④ SMBEntry → Track：标题去扩展名、path=本地缓存 URL、stableId 透传、duration nil
//

import Foundation
import Testing

struct SMBIdentityTests {
    @Test("baseURL 显式带端口；SMBServer host 规范化后小写")
    func baseURL() throws {
        let manual = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        #expect(manual.absoluteString == "smb://nas.local:445")
        #expect(WebDAVCacheLayout.hostComponent(baseURL: manual) == "nas.local-445")

        let server = SMBServer(
            displayName: "NAS",
            host: "NAS.Local",
            port: 4450,
            share: "Music",
            username: "alice"
        )
        let fromServer = try #require(SMBIdentity.baseURL(for: server))
        #expect(fromServer.absoluteString == "smb://nas.local:4450")
        #expect(WebDAVCacheLayout.hostComponent(baseURL: fromServer) == "nas.local-4450")
    }

    @Test("stableID = smb:<host-port>:<sha256(remotePath)> 且稳定")
    func stableIDFormatAndStability() throws {
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let remote = SMBIdentity.entryRemotePath(share: "Music", directory: "Artist/Album", name: "Song.mp3")
        #expect(remote == "Music/Artist/Album/Song.mp3")

        let first = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        let second = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        #expect(first == second)
        #expect(first == "smb:nas.local-445:\(WebDAVCacheLayout.remotePathHash(remote))")
    }

    @Test("不同共享 / 不同端口 → 不同 stableID；同路径不同共享哈希不同")
    func stableIDIsolatesSharesAndPorts() throws {
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let music = SMBIdentity.entryRemotePath(share: "Music", directory: "Album", name: "Song.mp3")
        let publicShare = SMBIdentity.entryRemotePath(share: "Public", directory: "Album", name: "Song.mp3")
        #expect(music != publicShare)
        #expect(
            SMBIdentity.stableID(baseURL: base, remotePath: music)
                != SMBIdentity.stableID(baseURL: base, remotePath: publicShare)
        )

        let otherPort = try #require(SMBIdentity.baseURL(host: "nas.local", port: 446))
        #expect(
            SMBIdentity.stableID(baseURL: base, remotePath: music)
                != SMBIdentity.stableID(baseURL: otherPort, remotePath: music)
        )
    }

    @Test("路径规范化：空目录 = share；重复斜杠 / . 归一；拒绝 .. 回退安全值")
    func pathNormalization() {
        #expect(SMBIdentity.directoryRemotePath(share: "Music", directory: "") == "Music")
        #expect(SMBIdentity.directoryRemotePath(share: "Music", directory: "//Artist/./Album/") == "Music/Artist/Album")
        #expect(SMBIdentity.entryRemotePath(share: "Music", directory: "//Artist", name: "Song.mp3") == "Music/Artist/Song.mp3")
        #expect(SMBIdentity.smbPath(directory: "Artist", name: "Song.mp3") == "Artist/Song.mp3")
        #expect(SMBIdentity.smbPath(directory: "", name: "Song.mp3") == "Song.mp3")
        // 非法路径（..）按原样回退为空段，不越出共享根
        #expect(SMBIdentity.smbPath(directory: "../..", name: "Song.mp3") == "Song.mp3")
    }

    @Test("NFC / NFD 文件名命中同一个 stableID（归一在 remotePathHash）")
    func stableIDUnicodeNormalization() throws {
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let nfc = SMBIdentity.entryRemotePath(share: "Music", directory: "", name: "caf\u{00E9}.mp3")
        let nfd = SMBIdentity.entryRemotePath(share: "Music", directory: "", name: "cafe\u{0301}.mp3")
        // Swift String 按 Unicode 规范等价比较（NFC == NFD）；用 UTF-8 字节证明输入确实不同
        #expect(Array(nfc.utf8) != Array(nfd.utf8))
        #expect(
            SMBIdentity.stableID(baseURL: base, remotePath: nfc)
                == SMBIdentity.stableID(baseURL: base, remotePath: nfd)
        )
    }
}

struct SMBRootPathTests {
    @Test("rootPath → pathStack：空 = 共享根；逐级累积；非法回落空")
    func rootPathStack() {
        #expect(RemoteLibraryRootPath.pathStack("") == [])
        #expect(RemoteLibraryRootPath.pathStack("/musics/") == ["musics"])
        #expect(RemoteLibraryRootPath.pathStack("Parent/musics") == ["Parent", "Parent/musics"])
        #expect(RemoteLibraryRootPath.pathStack("a/../b") == [])
        #expect(RemoteLibraryRootPath.pathStack("//nas/Public/musics") == [])
    }

    @Test("rootPath 规范化：去首尾与重复斜杠、丢弃 .、拒绝 .. 与绝对地址")
    func rootPathNormalize() {
        #expect(RemoteLibraryRootPath.normalize("")?.isEmpty == true)
        #expect(RemoteLibraryRootPath.normalize("  /music//rock/  ") == "music/rock")
        #expect(RemoteLibraryRootPath.normalize("./music/./a") == "music/a")
        #expect(RemoteLibraryRootPath.normalize("music/../etc") == nil)
        #expect(RemoteLibraryRootPath.normalize("//nas/Public/musics") == nil)
        #expect(RemoteLibraryRootPath.normalize("C:/musics") == nil)
        #expect(RemoteLibraryRootPath.normalize("smb://nas/Public") == nil)
        #expect(RemoteLibraryRootPath.normalizedForStorage("music/../etc").isEmpty)
    }
}

struct SMBCacheLayoutTests {
    @Test("SMB 缓存根 = Caches/SMB，与 WebDAV 分目录")
    func cacheRoot() {
        let smbRoot = WebDAVCacheStore.smbDefaultRootURL()
        let webDAVRoot = WebDAVCacheStore.defaultRootURL()
        #expect(smbRoot.lastPathComponent == "SMB")
        #expect(webDAVRoot.lastPathComponent == "WebDAV")
        #expect(smbRoot != webDAVRoot)
        #expect(smbRoot.path.hasSuffix("/Caches/SMB"))
    }

    @Test("缓存布局 remotePath 带 share 前缀：同主机不同共享不同 key")
    func cacheLayoutUsesSharePrefix() throws {
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let music = SMBIdentity.entryRemotePath(share: "Music", directory: "Album", name: "Song.mp3")
        let publicShare = SMBIdentity.entryRemotePath(share: "Public", directory: "Album", name: "Song.mp3")
        let musicPath = WebDAVCacheLayout.relativePath(baseURL: base, remotePath: music)
        let publicPath = WebDAVCacheLayout.relativePath(baseURL: base, remotePath: publicShare)
        #expect(musicPath.hasPrefix("nas.local-445/"))
        #expect(musicPath != publicPath)
        #expect(musicPath.hasSuffix(".mp3"))
        #expect(WebDAVCacheLayout.fileExtension(remotePath: music) == "mp3")
    }

    @Test("复用 WebDAVCacheStore：commit 后按共享隔离命中，.part 不算命中")
    func cacheStoreIsolatesShares() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("smb-cache-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WebDAVCacheStore(rootURL: root)
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let music = SMBIdentity.entryRemotePath(share: "Music", directory: "", name: "Song.mp3")
        let publicShare = SMBIdentity.entryRemotePath(share: "Public", directory: "", name: "Song.mp3")
        let relative = WebDAVCacheLayout.relativePath(baseURL: base, remotePath: music)

        let (partURL, finalURL) = try await store.prepare(baseURL: base, remotePath: music)
        #expect(!(await store.isCached(baseURL: base, remotePath: music)))
        try Data([1, 2, 3]).write(to: partURL)
        try await store.commit(
            part: partURL,
            final: finalURL,
            relativePath: relative,
            size: 3,
            offlineRetained: false
        )

        let musicCached = await store.isCached(baseURL: base, remotePath: music)
        let publicCached = await store.isCached(baseURL: base, remotePath: publicShare)
        #expect(musicCached)
        #expect(!publicCached)
        #expect(await store.cachedURL(baseURL: base, remotePath: music)?.path == finalURL.path)
    }
}

struct SMBEntryTrackTests {
    @Test("SMBEntry → Track：标题去扩展名、path=缓存 URL、stableId 透传、duration nil")
    func entryToTrack() throws {
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let entry = SMBEntry(name: "My Song.flac", isDirectory: false, size: 12_345, modifiedDate: nil)
        let remote = SMBIdentity.entryRemotePath(share: "Music", directory: "Album", name: entry.name)
        let stableID = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        let localURL = WebDAVCacheLayout.fileURL(root: URL(fileURLWithPath: "/tmp/smb-cache"), baseURL: base, remotePath: remote)
        let track = SMBIdentity.makeTrack(entry: entry, stableID: stableID, fileURL: localURL)

        #expect(track.title == "My Song")
        #expect(track.path == localURL.path)
        #expect(track.stableId == stableID)
        #expect(track.fileSize == 12_345)
        #expect(track.durationMs == nil)
    }

    @Test("无扩展名条目：标题保留原名")
    func entryWithoutExtension() throws {
        let base = try #require(SMBIdentity.baseURL(host: "nas.local", port: 445))
        let entry = SMBEntry(name: "Track", isDirectory: false, size: nil, modifiedDate: nil)
        let remote = SMBIdentity.entryRemotePath(share: "Music", directory: "", name: entry.name)
        let track = SMBIdentity.makeTrack(
            entry: entry,
            stableID: SMBIdentity.stableID(baseURL: base, remotePath: remote),
            fileURL: URL(fileURLWithPath: "/tmp/Track")
        )
        #expect(track.title == "Track")
        #expect(track.fileSize == nil)
    }
}
