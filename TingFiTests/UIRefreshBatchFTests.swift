//
//  UIRefreshBatchFTests.swift
//  TingFiTests
//
//  UI 刷新批 6（2026-12-08）：P06 智能歌单规则广播 / F06 CarPlay 内容刷新 /
//  L01 iOS 封面刷新 / O01 删歌单后小组件 / L03 Spotlight 失效钩子。
//
//  行为用例只有 P06 能脱离真机验证（通知计数）；其余是**形状守卫**（订阅点 / 调用点
//  被删即红），真机效果按审计口径交用户验收。
//

import Foundation
import Testing

@testable import TingFi

/// 通知计数（NSLock 保护；queue: nil 的回调在 post 线程同步执行）。
private final class BatchFNotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == 0
    }
}

@Suite("UI 刷新批 6（P06 / F06 / L01 / O01 / L03）")
struct UIRefreshBatchFTests {
    // MARK: - 支撑

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 去注释后的代码（形状断言只看代码，不看注释里的反例）。
    private static func code(_ relativePath: String) throws -> String {
        AppNotificationContract.stripComments(source: try source(relativePath)).code
    }

    private static func body(_ function: String, in relativePath: String) throws -> String {
        try AppNotificationContract.functionBody(named: function, in: code(relativePath)) ?? ""
    }

    // MARK: - P06 智能歌单规则

    @Test("P06：规则保存成功只广播一次 .playlistsChanged；纯 save 不广播")
    @MainActor
    func smartRuleSaveBroadcastsOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("uitype-f6-\(UUID().uuidString)", isDirectory: true)
        let url = directory.appendingPathComponent("rules.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let counter = BatchFNotificationCounter()
        let token = NotificationCenter.default.addObserver(
            forName: .playlistsChanged,
            object: nil,
            queue: nil
        ) { _ in
            counter.increment()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let rule = SmartPlaylistRule(
            name: "批 6 规则",
            matchMode: .all,
            conditions: [SmartPlaylistRuleCondition(field: .title, matchOperator: .contains, text: "x")]
        )

        // 纯写入（备份导入等后台路径）：不广播，避免在非主线程发事件
        #expect(SmartPlaylistRuleStore.save([rule], to: url))
        #expect(counter.isEmpty, "save() 不应广播，实际 \(counter.count) 次")

        // 写入口：成功才广播，一次调用一次广播（新建 / 编辑 / 删除都走这一条）
        let updated = SmartPlaylistRuleStore.upserting(rule, into: SmartPlaylistRuleStore.load(from: url))
        #expect(SmartPlaylistRuleStore.saveAndBroadcast(updated, to: url))
        #expect(counter.count == 1, "一次保存应恰好广播 1 次，实际 \(counter.count) 次")

        // 删除同样一次
        let removed = SmartPlaylistRuleStore.removing(id: rule.id, from: updated)
        #expect(SmartPlaylistRuleStore.saveAndBroadcast(removed, to: url))
        #expect(counter.count == 2, "一次删除应再广播 1 次，实际 \(counter.count) 次")

        // 写入失败（url 为 nil）：不广播
        #expect(!SmartPlaylistRuleStore.saveAndBroadcast(updated, to: nil))
        #expect(counter.count == 2, "写失败不应广播，实际 \(counter.count) 次")
    }

    @Test("P06：新建 / 编辑 / 删除都经 saveAndBroadcast（macOS 侧栏 + iOS 歌单页）")
    func smartRuleWriteEntriesUseBroadcast() throws {
        for (file, function) in [
            ("TingFi/Views/Playlists/PlaylistsScreen.swift", "saveSmartRule"),
            ("TingFi/Views/Playlists/PlaylistsScreen.swift", "deleteSmartRule"),
            ("TingFi/Mac/MacAlbumArtistViews.swift", "saveSmartRule"),
            ("TingFi/Mac/MacAlbumArtistViews.swift", "deleteSmartRule"),
            ("TingFi/Mac/MacLibraryView+Sidebar.swift", "saveSmartRule"),
            ("TingFi/Mac/MacLibraryView+Sidebar.swift", "deleteSmartRule"),
        ] {
            #expect(
                try Self.body(function, in: file).contains("saveAndBroadcast("),
                "\(file) \(function) 未走 saveAndBroadcast → 规则变化不广播，侧栏/详情不刷新"
            )
        }
    }

    // MARK: - F06 CarPlay

    @Test("F06：CarPlay 订阅收藏/歌单事件、去抖重建、断开与释放都摘观察者")
    func carPlayRefreshesContentTabs() throws {
        let file = "TingFi/CarPlaySceneDelegate.swift"
        let code = try Self.code(file)
        #expect(AppNotificationContract.subscribeSites(constant: "favoritesChanged", in: code) >= 1)
        #expect(AppNotificationContract.subscribeSites(constant: "playlistsChanged", in: code) >= 1)
        #expect(code.contains("removeObserver"))
        #expect(code.contains("updateTemplates"))
        // 断开路径：didDisconnect 之后（同一方法体内）必须摘观察者
        if let start = code.range(of: "didDisconnectInterfaceController") {
            let tail = String(code[start.lowerBound...].prefix(600))
            #expect(tail.contains("removeContentObservers()"), "didDisconnect 未摘观察者 → 重连后重复注册")
        } else {
            Issue.record("找不到 didDisconnectInterfaceController")
        }
        // 释放兜底：deinit 也要摘（didDisconnect 可能不回调）
        #expect(code.contains("deinit"))
    }

    // MARK: - L01 iOS 封面

    @Test("L01：曲目行与专辑详情订阅 .tingfiArtworkRefreshed")
    func artworkRefreshSubscriptions() throws {
        for file in ["TingFi/Views/Player/TrackRowView.swift", "TingFi/Views/Albums/AlbumViews+AlbumDetail.swift"] {
            let code = try Self.code(file)
            #expect(
                AppNotificationContract.subscribeSites(constant: "tingfiArtworkRefreshed", in: code) >= 1,
                "\(file) 未订阅 .tingfiArtworkRefreshed → 重写封面后旧图常驻"
            )
        }
    }

    // MARK: - O01 删歌单后小组件

    @Test("O01：deletePlaylist 成功后重建小组件数据并 reload")
    func deletePlaylistRefreshesWidget() throws {
        let deleteBody = try Self.body("deletePlaylist", in: "TingFi/Services/AppCoordinator+ImportExport.swift")
        #expect(deleteBody.contains("rebuildWidgetPlaylists()"))

        let rebuildBody = try Self.body("rebuildWidgetPlaylists", in: "TingFi/Services/AppCoordinator+iCloud.swift")
        #expect(rebuildBody.contains("updateWidgetPlaylists(playlists:"))
        let updateBody = try Self.body("updateWidgetPlaylists", in: "TingFi/Services/AppCoordinator+iCloud.swift")
        #expect(updateBody.contains("WidgetCenter.shared.reloadAllTimelines()"))
    }

    // MARK: - L03 Spotlight

    @Test("L03：曲目删除 / 歌单删除 / 歌单改名都触发索引重建")
    func spotlightInvalidationHooks() throws {
        #expect(try Self.body("delete", in: "TingFi/Services/TrackDeletionService.swift")
            .contains("LibraryMutationSpotlightRefresh.scheduleReindex()"))
        #expect(try Self.body("deletePlaylist", in: "TingFi/Services/AppCoordinator+ImportExport.swift")
            .contains("LibraryMutationSpotlightRefresh.scheduleReindex()"))
        #expect(try Self.body("renamePlaylist", in: "TingFi/Services/AppCoordinator+ImportExport.swift")
            .contains("LibraryMutationSpotlightRefresh.scheduleReindex()"))
    }

    // MARK: - 反向哨兵：唯一字面 post 点仍是 1 处

    @Test("P06：.playlistsChanged 的字面 post 仍只有一处（广播出口）")
    func singleLiteralPostSite() throws {
        var allCode = ""
        for file in try Self.allAppSwiftFiles() {
            allCode += try Self.code(file)
        }
        #expect(AppNotificationContract.postSites(constant: "playlistsChanged", in: allCode) == 1)
    }

    private static func allAppSwiftFiles() throws -> [String] {
        let root = repoRoot.appendingPathComponent("TingFi")
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            result.append(url.path.replacingOccurrences(of: repoRoot.path + "/", with: ""))
        }
        return result
    }
}
