//
//  NonMusicVisibilityTests.swift
//  TingFiTests
//
//  非音乐标记（is_non_music）：迁移幂等 / 模型兼容 / 写入口 / Mac 侧栏与右键菜单形状契约（2026-12-30）。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

@Suite("非音乐标记迁移与模型兼容")
struct NonMusicMigrationTests {
    @Test("老库无 is_non_music 列 → 补列幂等 → 既有行回填 0")
    func legacyTrackTableGetsNonMusicColumn() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE track (
                    id INTEGER PRIMARY KEY,
                    stable_id TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL,
                    path TEXT NOT NULL
                )
            """)
            try db.execute(sql: "INSERT INTO track (stable_id, title, path) VALUES ('old', 'Old', 'a.mp3')")
            try DatabaseManager.addTrackNonMusicColumnIfNeeded(db)
            try DatabaseManager.addTrackNonMusicColumnIfNeeded(db)
            let columns = Set(try db.columns(in: "track").map(\.name))
            #expect(columns.contains("is_non_music"))
            let value = try Int.fetchOne(db, sql: "SELECT is_non_music FROM track WHERE stable_id = 'old'")
            #expect(value == 0)
        }
    }

    @Test("旧 JSON 无 is_non_music 解码为 false；true 可往返")
    func trackJSONCompatibility() throws {
        let legacy = """
        {"stable_id":"abc","title":"T","path":"a.mp3","has_embedded_art":false}
        """
        let decoded = try JSONDecoder().decode(Track.self, from: Data(legacy.utf8))
        #expect(decoded.isNonMusic == false)

        var track = Track(stableId: "n1", title: "n1", path: "Music/n1.mp3")
        track.hasEmbeddedArt = false
        track.isNonMusic = true
        let data = try JSONEncoder().encode(track)
        let roundTrip = try JSONDecoder().decode(Track.self, from: data)
        #expect(roundTrip.isNonMusic == true)
    }

    @Test("新库建表含 is_non_music 列")
    func freshSchemaHasNonMusicColumn() throws {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        try queue.read { db in
            let columns = Set(try db.columns(in: "track").map(\.name))
            #expect(columns.contains("is_non_music"))
        }
    }

    @Test("setTrackNonMusic 写入口往返")
    func writeEntryRoundTrips() throws {
        let queue = try DatabaseQueue()
        let manager = DatabaseManager(dbWriter: queue)
        try manager.createTables()
        try manager.upsertTrack(Track(stableId: "n-write", title: "n-write", path: "Music/n-write.mp3"))
        try manager.setTrackNonMusic(stableId: "n-write", isNonMusic: true)
        var track = try #require(try manager.getTrack(byStableId: "n-write"))
        #expect(track.isNonMusic == true)
        try manager.setTrackNonMusic(stableId: "n-write", isNonMusic: false)
        track = try #require(try manager.getTrack(byStableId: "n-write"))
        #expect(track.isNonMusic == false)
    }
}

@Suite("非音乐 UI 形状契约（源码扫描）")
struct NonMusicUIShapeContractTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("侧栏分区、内容复用曲目列表、右键菜单切换项、唯一写入口")
    func nonMusicUIShape() throws {
        #expect(try source("TingFi/Services/MacLibrarySelection.swift").contains("case nonMusic = \"non_music\""))
        let sidebar = try source("TingFi/Mac/MacLibraryView+Sidebar.swift")
        #expect(sidebar.contains("sidebarSections"))
        #expect(sidebar.contains("nonMusicTracks"))
        let content = try source("TingFi/Mac/MacLibraryView+Content.swift")
        #expect(content.contains("case .nonMusic:"))
        #expect(content.contains("MacTrackListView("))
        let menu = try source("TingFi/Mac/MacTrackContextMenu.swift")
        #expect(menu.contains("appCoordinator.setTrackNonMusic(stableId:"))
        #expect(menu.contains("context_mark_non_music"))
        #expect(menu.contains("context_unmark_non_music"))
        #expect(try source("TingFi/Services/DatabaseManager+Tracks.swift").contains("func setTrackNonMusic(stableId:"))
        #expect(try source("TingFi/Services/AppCoordinator.swift").contains("func setTrackNonMusic(stableId:"))
    }

    @Test("新增非音乐文案在全部 8 个 lproj 存在")
    func localizationKeysExistInAllLocales() throws {
        let locales = ["en", "es", "fr", "ja", "ko", "ru", "zh-Hans", "zh-Hant"]
        let keys = [
            "context_mark_non_music",
            "context_unmark_non_music",
            "feedback_non_music_update_failed",
            "non_music",
        ]
        for locale in locales {
            let text = try source("TingFi/Resources/\(locale).lproj/Localizable.strings")
            for key in keys {
                #expect(text.contains("\"\(key)\" ="), "\(locale) 缺 key：\(key)")
            }
        }
    }
}
