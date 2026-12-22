//
//  SMBLibraryPlanTests.swift
//  TingFiMacTests
//
//  网络曲库 SMB 批次 SMB-4 · 入库纯逻辑单测（2026-12-22）。
//  TingFiMacTests 直接编译纯逻辑源（无 @testable import）。
//  覆盖：share 前缀入库根 / 包含判定 / SMBEntry→remoteFile / stableId 与浏览页一致 /
//  shareRelativePath 往返 / 增量计划复用。
//

import Foundation
import Testing

struct SMBLibraryPlanTests {
    private func makeServer(
        host: String = "nas.local",
        port: Int = 445,
        share: String = "Music",
        rootPath: String = "music"
    ) -> SMBServer {
        SMBServer(
            displayName: "NAS",
            host: host,
            port: port,
            share: share,
            username: "u",
            rootPath: rootPath
        )
    }

    @Test("入库根 = 带 share 前缀的 rootPath；空 rootPath = 未启用")
    func rootPrefixIncludesShare() {
        let server = makeServer(rootPath: "/music/rock/")
        #expect(SMBLibraryPlan.isEnabled(server))
        #expect(SMBLibraryPlan.rootPrefix(for: server) == "Music/music/rock")

        let disabled = makeServer(rootPath: "")
        #expect(!SMBLibraryPlan.isEnabled(disabled))
        #expect(SMBLibraryPlan.rootPrefix(for: disabled) == nil)
        #expect(!SMBLibraryPlan.contains(remotePath: "Music/music/a.mp3", server: disabled))

        let invalid = makeServer(rootPath: "../etc")
        #expect(!SMBLibraryPlan.isEnabled(invalid))
        #expect(SMBLibraryPlan.rootPrefix(for: invalid) == nil)
    }

    @Test("包含判定：带 share 前缀 + 段边界；空 rootPath 恒 false")
    func containsRespectsShareAndSegmentBoundary() {
        let server = makeServer(rootPath: "music/rock")
        #expect(SMBLibraryPlan.contains(remotePath: "Music/music/rock/a.mp3", server: server))
        #expect(SMBLibraryPlan.contains(remotePath: "/Music/music/rock/sub/a.flac", server: server))
        #expect(!SMBLibraryPlan.contains(remotePath: "Music/music/rock2/a.mp3", server: server))
        #expect(!SMBLibraryPlan.contains(remotePath: "Music/music/a.mp3", server: server))
        #expect(!SMBLibraryPlan.contains(remotePath: "Other/music/rock/a.mp3", server: server))

        // 共享名含空格（WebDAVCacheLayout.normalize 不破坏空格）
        let spaced = makeServer(share: "My Share", rootPath: "music")
        #expect(SMBLibraryPlan.rootPrefix(for: spaced) == "My Share/music")
        #expect(SMBLibraryPlan.contains(remotePath: "My Share/music/a.mp3", server: spaced))
    }

    @Test("SMBEntry → remoteFile：仅音频；remotePath 带 share 前缀")
    func remoteFileMapping() {
        let server = makeServer(rootPath: "music/rock")
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        let audio = SMBEntry(name: "a.mp3", isDirectory: false, size: 123, modifiedDate: modified)
        let file = SMBLibraryPlan.remoteFile(for: audio, directory: "music/rock", server: server)
        #expect(file == WebDAVLibraryRemoteFile(
            remotePath: "Music/music/rock/a.mp3",
            size: 123,
            lastModified: modified
        ))
        let dir = SMBEntry(name: "sub.mp3", isDirectory: true, size: nil, modifiedDate: nil)
        #expect(SMBLibraryPlan.remoteFile(for: dir, directory: "music/rock", server: server) == nil)
        let cover = SMBEntry(name: "cover.jpg", isDirectory: false, size: 10, modifiedDate: nil)
        #expect(SMBLibraryPlan.remoteFile(for: cover, directory: "music/rock", server: server) == nil)
    }

    @Test("stableId 与浏览页 SMBIdentity 同一口径（无第二份 hash）")
    func stableIDMatchesBrowseIdentity() throws {
        let server = makeServer(host: "NAS.Local", port: 4450, rootPath: "music")
        let base = try #require(SMBIdentity.baseURL(for: server))
        let remote = "Music/music/a.mp3"
        let expected = SMBIdentity.stableID(baseURL: base, remotePath: remote)
        #expect(SMBLibraryPlan.stableID(server: server, remotePath: remote) == expected)
        #expect(expected.hasPrefix("smb:nas.local-4450:"))
        #expect(expected == SMBIdentity.stableID(
            hostComponent: WebDAVCacheLayout.hostComponent(baseURL: base),
            remotePath: remote
        ))
    }

    @Test("shareRelativePath 往返：带 share remotePath ↔ 共享根相对路径")
    func shareRelativePathRoundTrip() {
        let remote = SMBIdentity.entryRemotePath(share: "Music", directory: "Artist/Album", name: "Song.mp3")
        #expect(remote == "Music/Artist/Album/Song.mp3")
        #expect(SMBIdentity.shareRelativePath(share: "Music", remotePath: remote) == "Artist/Album/Song.mp3")
        #expect(SMBIdentity.shareRelativePath(share: "Music", remotePath: "Music") == "")
        #expect(SMBIdentity.shareRelativePath(share: "Music", remotePath: "Other/a.mp3") == nil)
        #expect(SMBIdentity.shareRelativePath(share: "Music", remotePath: "Music2/a.mp3") == nil)
    }

    @Test("增量计划直接复用 WebDAVLibraryIncrementalPlan（根 = share 前缀）")
    func incrementalPlanReusesWebDAVPlan() {
        let root = "Music/music"
        let fresh = WebDAVLibraryRemoteFile(
            remotePath: "Music/music/new.mp3",
            size: 10,
            lastModified: Date(timeIntervalSince1970: 1_000)
        )
        let changed = WebDAVLibraryRemoteFile(
            remotePath: "Music/music/changed.mp3",
            size: 99,
            lastModified: Date(timeIntervalSince1970: 1_000)
        )
        let same = WebDAVLibraryRemoteFile(
            remotePath: "Music/music/same.mp3",
            size: 5,
            lastModified: Date(timeIntervalSince1970: 1_000)
        )
        let outside = WebDAVLibraryRemoteFile(
            remotePath: "Music/other/ignored.mp3",
            size: 1,
            lastModified: Date(timeIntervalSince1970: 1_000)
        )
        let existing = [
            WebDAVLibraryExistingRow(
                stableId: "id-changed",
                remotePath: "Music/music/changed.mp3",
                size: 50,
                modificationDateMicros: 1_000_000_000
            ),
            WebDAVLibraryExistingRow(
                stableId: "id-same",
                remotePath: "Music/music/same.mp3",
                size: 5,
                modificationDateMicros: 1_000_000_000
            ),
            WebDAVLibraryExistingRow(
                stableId: "id-gone",
                remotePath: "Music/music/gone.mp3",
                size: 7,
                modificationDateMicros: 1_000_000_000
            ),
        ]
        let changes = WebDAVLibraryIncrementalPlan.plan(
            remote: [fresh, changed, same, outside],
            existing: existing,
            root: root
        )
        #expect(changes.contains(.insert(fresh)))
        #expect(changes.contains(.update(changed, stableId: "id-changed")))
        #expect(changes.contains(.delete(stableId: "id-gone", remotePath: "Music/music/gone.mp3")))
        #expect(changes.count == 3)
    }
}
