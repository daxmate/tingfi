//
//  SMBLibraryRenameTests.swift
//  TingFiTests
//
//  网络曲库 · SMB 改名后的库行连续性迁移（2026-12-22），镜像 WebDAV 同款测试。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

struct SMBLibraryRenameTests {
    private func makeManager() throws -> DatabaseManager {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        return manager
    }

    @Test("SMB 改名映射：remotePath 变 → stableId 变；仅斜杠归一不变 → nil")
    func renameRemapping() throws {
        let base = try #require(SMBIdentity.baseURL(host: "xnas.local", port: 445))
        let mapping = SMBIdentity.renameRemapping(
            baseURL: base,
            oldRemotePath: "Public/musics/a.mp3",
            newRemotePath: "Public/musics/Artist - Title.mp3"
        )
        #expect(mapping != nil)
        #expect(mapping?.old != mapping?.new)
        #expect(SMBIdentity.renameRemapping(
            baseURL: base,
            oldRemotePath: "Public/musics/a.mp3",
            newRemotePath: "/Public/musics/a.mp3"
        ) == nil)
    }

    @Test("改名后 SMB 库行按新 stableId 仍能收藏 / 歌单命中")
    func renameKeepsLibraryRelationships() throws {
        let manager = try makeManager()
        let base = try #require(SMBIdentity.baseURL(host: "xnas.local", port: 445))
        let serverID = UUID().uuidString
        let oldRemote = "Public/musics/a.mp3"
        let newRemote = "Public/musics/Artist - Title.mp3"
        let oldId = SMBIdentity.stableID(baseURL: base, remotePath: oldRemote)
        let newId = SMBIdentity.stableID(baseURL: base, remotePath: newRemote)
        try manager.applySMBLibraryChanges(
            serverID: serverID,
            hostComponent: WebDAVCacheLayout.hostComponent(baseURL: base),
            changes: [.insert(WebDAVLibraryRemoteFile(remotePath: oldRemote, size: 10, lastModified: nil))]
        )
        try manager.addToFavorites(trackStableId: oldId)
        let playlist = try manager.createPlaylist(title: "P1")
        let playlistId = try #require(playlist.id)
        try manager.addToPlaylist(playlistId: playlistId, trackStableId: oldId)

        let migrated = try SMBLibraryRename.applySuccessfulRename(
            baseURL: base,
            oldRemotePath: oldRemote,
            newRemotePath: newRemote,
            database: manager
        )
        #expect(migrated == newId)
        #expect(try manager.getTrack(byStableId: oldId) == nil)
        let newRow = try #require(try manager.getTrack(byStableId: newId))
        #expect(newRow.isSMB)
        #expect(newRow.remotePath == newRemote)
        #expect(newRow.path == newRemote)
        #expect(try manager.isFavorite(trackStableId: newId))
        #expect(try manager.isFavorite(trackStableId: oldId) == false)
        let items = try manager.getPlaylistItems(playlistId: playlistId)
        #expect(items.map(\.trackStableId) == [newId])
    }

    @Test("旧行不存在：无操作返回 nil")
    func renameMissingRowReturnsNil() throws {
        let manager = try makeManager()
        let base = try #require(SMBIdentity.baseURL(host: "xnas.local", port: 445))
        let migrated = try SMBLibraryRename.applySuccessfulRename(
            baseURL: base,
            oldRemotePath: "Public/musics/missing.mp3",
            newRemotePath: "Public/musics/new.mp3",
            database: manager
        )
        #expect(migrated == nil)
    }
}
