//
//  SmartPlaylistRuleStore.swift
//  TingFi
//
//  用户自定义智能歌单的持久化 + 求值服务（P1-B6，2026-12-03）。
//
//  存储沿用 RecommendationStore 的先例：App Support JSON，不建表、不迁移。
//  - 文档带 version；版本高于当前（旧 App 读到新文件）→ 返回空集，不崩。
//  - 解码失败 → 空集，不崩。
//
//  求值上下文一次批量加载（专辑年份 / 专辑名 / 艺人名 / 播放次数），禁止逐曲查库。
//

import Foundation
@preconcurrency import GRDB

/// 持久化文档（version 字段用于未来降级）。
struct SmartPlaylistRuleDocument: Codable, Equatable, Sendable {
    var version: Int
    var rules: [SmartPlaylistRule]

    init(version: Int = SmartPlaylistRuleStore.currentVersion, rules: [SmartPlaylistRule]) {
        self.version = version
        self.rules = rules
    }
}

enum SmartPlaylistRuleStore {
    static let fileName = "smart-playlist-rules.json"
    static let currentVersion = 1

    // MARK: - 存储位置

    static func defaultURL(fileManager: FileManager = .default) -> URL? {
        #if os(macOS)
            guard let root = LibraryRoot.macAppSupportRootURL(fileManager: fileManager) else { return nil }
            return root.appendingPathComponent(fileName)
        #else
            guard let root = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                return nil
            }
            return root.appendingPathComponent(fileName)
        #endif
    }

    // MARK: - 读取 / 写入

    /// 读取规则；文件不存在、解码失败、版本过高均回落空集。
    static func load(from url: URL?) -> [SmartPlaylistRule] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        guard let document = try? JSONDecoder().decode(SmartPlaylistRuleDocument.self, from: data) else {
            return []
        }
        guard document.version <= currentVersion else { return [] }
        return document.rules
    }

    @discardableResult
    static func save(_ rules: [SmartPlaylistRule], to url: URL?) -> Bool {
        guard let url else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let document = SmartPlaylistRuleDocument(rules: rules)
            try encoder.encode(document).write(to: url, options: .atomic)
            return true
        } catch {
            AppLog.warn(.general, "⚠️ 智能歌单规则写入失败：\(error)")
            return false
        }
    }

    /// 保存规则，**写成功后**广播一次 `.playlistsChanged`。
    ///
    /// 智能歌单规则存在 JSON 文件、不经 `AppCoordinator`，视图订阅方却只认歌单事件；
    /// 复用既有事件（不新增通知名，白名单零改动）。一次调用 = 一次广播：
    /// 新建 / 编辑 / 删除都已合并成「读 → 改 → 写」一次调用，不会连发。
    /// 调用方必须在主线程（订阅方均为 @MainActor 视图）。
    @discardableResult
    static func saveAndBroadcast(_ rules: [SmartPlaylistRule], to url: URL?) -> Bool {
        guard save(rules, to: url) else { return false }
        PlaylistChangeBroadcaster.post()
        return true
    }

    // MARK: - 增删改查（纯数组操作，便于单测）

    static func upserting(_ rule: SmartPlaylistRule, into rules: [SmartPlaylistRule]) -> [SmartPlaylistRule] {
        var result = rules
        if let index = result.firstIndex(where: { $0.id == rule.id }) {
            result[index] = rule
        } else {
            result.append(rule)
        }
        return result
    }

    static func removing(id: UUID, from rules: [SmartPlaylistRule]) -> [SmartPlaylistRule] {
        rules.filter { $0.id != id }
    }

    static func rule(id: UUID, in rules: [SmartPlaylistRule]) -> SmartPlaylistRule? {
        rules.first { $0.id == id }
    }
}

// MARK: - 求值服务

enum SmartPlaylistRuleEngine {
    /// 一次批量加载规则求值上下文（三次聚合查询，不逐曲查库）。
    static func makeContext() throws -> SmartPlaylistRuleContext {
        try DatabaseManager.shared.read { db in
            var context = SmartPlaylistRuleContext()

            let albums = try Album.fetchAll(db)
            for album in albums {
                guard let id = album.id else { continue }
                context.albumTitlesById[id] = album.title
                if let year = album.year {
                    context.albumYearsById[id] = year
                }
            }

            let artists = try Artist.fetchAll(db)
            for artist in artists {
                guard let id = artist.id else { continue }
                context.artistNamesById[id] = artist.name
            }

            let rows = try Row.fetchAll(db, sql: """
            SELECT track_stable_id, COUNT(*) AS cnt
            FROM play_history
            GROUP BY track_stable_id
            """)
            for row in rows {
                let stableId: String = row["track_stable_id"]
                let count: Int = row["cnt"]
                context.playCountsByStableId[stableId] = count
            }

            return context
        }
    }

    /// 规则命中的曲目（一次取全量曲库 + 一次上下文，再纯函数过滤）。
    static func tracks(for rule: SmartPlaylistRule, context: SmartPlaylistRuleContext? = nil) throws -> [Track] {
        guard rule.isValid else { return [] }
        let resolvedContext = try context ?? makeContext()
        // 主曲库可见性过滤（服务器曲目开关 + macOS 非音乐隐藏）
        let allTracks = try LibraryReads.mainLibraryTracks()
        return allTracks.filter { rule.evaluate(track: $0, context: resolvedContext) }
    }

    /// 多条规则的命中数量（共用一次曲库 + 一次上下文）。
    static func counts(for rules: [SmartPlaylistRule]) throws -> [UUID: Int] {
        guard !rules.isEmpty else { return [:] }
        let context = try makeContext()
        // 与 tracks(for:) 同口径：主曲库可见性过滤
        let allTracks = try LibraryReads.mainLibraryTracks()
        var result: [UUID: Int] = [:]
        for rule in rules where rule.isValid {
            result[rule.id] = allTracks.reduce(into: 0) { count, track in
                if rule.evaluate(track: track, context: context) {
                    count += 1
                }
            }
        }
        return result
    }
}
