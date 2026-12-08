//
//  CarPlaySceneDelegate.swift
//  TingFi
//
//  CarPlay 场景生命周期、根界面（Tab 模板）装配、列表模板构建与导航、
//  列表封面/文字渲染。拆分见 CarPlay+Playback.swift（播放队列/NowPlaying）。
//
import CarPlay
import Foundation
import UIKit

class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    var interfaceController: CPInterfaceController?
    /// 播放页（封面 + 歌名/歌手 + 控制键 + 三行歌词）：didConnect 建立、didDisconnect 停订阅
    private(set) var playerPageController: CarPlayPlayerPageController?
    private var allSongsTemplate: CPListTemplate?
    /// 收藏 / 歌单 tab（F06）：收藏或歌单变化时就地重建，只换受影响的那一个 tab
    private var favoritesTemplate: CPListTemplate?
    private var playlistsTemplate: CPListTemplate?
    private var browseTemplate: CPListTemplate?
    private var tabBarTemplate: CPTabBarTemplate?
    /// 内容变化观察者（didConnect 装、didDisconnect / deinit 卸）。
    /// 放进容器是因为 deinit 是 nonisolated：`[NSObjectProtocol]` 非 Sendable，
    /// 直接读会编译报错；容器只在主线程增删。
    private let contentObserverTokens = CarPlayObserverTokens()
    /// 待重建的 tab（同一次变化里的多帧通知合并成一次重建）
    private var pendingContentTabs: Set<CarPlayContentTab> = []
    private var contentRefreshTask: Task<Void, Never>?
    var allSongsTracks: [Track] = []
    private var artistNameCache: [Int64: String] = [:]

    let incompatibleFormats = ["ogg", "opus", "dsf", "dff"]
    private let maxArtworkItems = 50
    private let carPlayPageSize = 200
    let maxQueueItems = 5000

    private var allSongsOffset = 0
    private var allSongsTotal = 0

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        // 播放页可见性回调（不可见时停掉 tick 刷新；见 CarPlay+PlayerPage.setVisible）
        interfaceController.delegate = self

        // 重连时先停掉上一份播放页（订阅 + 时钟），防同场景重复 didConnect 时旧控制器残活
        playerPageController?.stop()
        playerPageController = nil

        loadInitialCarPlayData()

        // Update SFBAudioEngine CarPlay status
        SFBAudioEngineManager.shared.updateCarPlayStatus()

        // 冷启动装配（2026-11-09）：车机直接接管屏幕时，App 启动只恢复过 UI 状态，
        // 音频会话 / 引擎 / 通知 / 远程命令都还没装 → 车机上的播放键落空。
        // 门闸在 AppLaunchBootstrap 内部，重复 didConnect 不会重复注册。
        AppLaunchBootstrap.ensure(reason: "carplay-connect")

        let allSongsTemplate = createAllSongsTab()
        self.allSongsTemplate = allSongsTemplate

        // 播放页不再占 tab 位（2026-09-16：歌词做进播放页后，「歌词」tab 取消）：
        // 由右上角「正在播放」按钮推入，见 CarPlay+Playback.showNowPlaying()。
        playerPageController = CarPlayPlayerPageController()

        let favoritesTemplate = createFavoritesTab()
        let playlistsTemplate = createPlaylistsTab()
        let browseTemplate = createBrowseTab()
        self.favoritesTemplate = favoritesTemplate
        self.playlistsTemplate = playlistsTemplate
        self.browseTemplate = browseTemplate

        // TabBar 能显示几个 tab 由 entitlement 决定（Apple 文档：maximumTabCount 是运行时取值，
        // 本项目 entitlement 下为 5）。现有 4 个入口不会顶到上限；真超了按上限截尾并打日志，
        // 不赌系统自己丢弃多余 tab。
        var tabTemplates: [CPTemplate] = [
            allSongsTemplate,
            favoritesTemplate,
            playlistsTemplate,
            browseTemplate,
        ]
        let maxTabs = max(CPTabBarTemplate.maximumTabCount, 1)
        if tabTemplates.count > maxTabs {
            AppLog.warn(.ui, "⚠️ CarPlay TabBar 上限 \(maxTabs)：只挂载前 \(maxTabs) 个入口")
            tabTemplates = Array(tabTemplates.prefix(maxTabs))
        }

        let tabBarTemplate = CPTabBarTemplate(templates: tabTemplates)
        self.tabBarTemplate = tabBarTemplate
        interfaceController.setRootTemplate(tabBarTemplate, animated: true, completion: nil)

        // F06：收藏 / 歌单在 App 内（或另一场景）变化后重建对应 tab。
        // 模板只在 didConnect 建一次时，会话内收藏新歌 / 新建歌单在车机上永远看不到。
        installContentObservers()

        // 曾在此 setupPlayerStateObserver()（监听 "PlayerStateChanged"）：2026-09-12 审计 P7 删除——
        // 该闭包无任何状态同步副作用，而 addObserver 的 token 从未保存/移除、didConnect 每次
        // 调用再注册一个 → CarPlay 反复插拔线性累积 observer（每次 NowPlaying 更新都会 post 一次）。
        // CarPlay 的 Now Playing 态由 MPNowPlayingInfoCenter + MPRemoteCommandCenter 驱动（见
        // PlayerEngine+NowPlaying.updateNowPlayingInfoEnhanced 里同步写入的 playbackState 与已启用的
        // remote commands），不需要额外通知桥。
        // 2026-09-16 事件层收口：该事件 0 订阅方 → post 点与常量一并删除（本注释保留历史理由）。
    }

    // CPTemplateApplicationSceneDelegate 的正式实现（didDisconnect，无 window 变体）。
    // ⚠️ 签名坑：Swift 导入协议时该方法的 label 是整段 `didDisconnectInterfaceController`，
    // 不是 `didDisconnect`（与 didConnect 不同，didConnect 无 window 变体 label 是 didConnect）。
    // 若写成 didDisconnect: 则未匹配任何协议要求 → 方法不被 @objc 化 → CarPlay 断开时
    // 系统回调不到这里（断开通知永不发送）；编译器还会报 "nearly matches didSelect" 警告。
    // 勿改回 didDisconnect: 签名。（2026-09-07 实测 iOS 26.5 SDK 定位）
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        self.interfaceController = nil
        removeContentObservers()
        tabBarTemplate = nil
        favoritesTemplate = nil
        playlistsTemplate = nil
        browseTemplate = nil
        // 播放页订阅（播放进度/当前曲目）随场景断开解除，下次连接重新建立
        playerPageController?.stop()
        playerPageController = nil

        AppLog.info(.ui, "🚗 CarPlay disconnected")
        // 通知主场景刷新布局：iOS 26 在 CarPlay 场景断开后可能不刷新主窗口
        // safe area，导致 safeAreaInset 内容（迷你播放条）残留在错误位置。
        NotificationCenter.default.post(name: .carPlaySceneDidDisconnect, object: nil)
        Task { @MainActor in
            SFBAudioEngineManager.shared.updateCarPlayStatus()
        }
    }

    /// 播放页控制器（**缺了就就地重建**）：
    /// 右上角「正在播放」按钮的唯一入口，绝不因控制器缺失退回系统的「正在播放」屏
    /// （系统屏不接受歌词注入 → 用户点了歌词入口却看到一页没有歌词的页面）。
    /// 走到重建说明场景时序异常（didConnect 重入 / 断开重连竞态），打一行日志便于真机排查。
    func playerPageControllerEnsuring() -> CarPlayPlayerPageController {
        if let playerPageController { return playerPageController }
        AppLog.warn(.ui, "⚠️ CarPlay 播放页控制器缺失 → 就地重建（场景时序异常？）")
        let controller = CarPlayPlayerPageController()
        playerPageController = controller
        return controller
    }

    deinit {
        // 场景断开后系统不一定再回调 didDisconnect（重连竞态 / 释放顺序），释放时兜底
        // 摘掉观察者，避免回调落在已释放实例上。
        for token in contentObserverTokens.values {
            NotificationCenter.default.removeObserver(token)
        }
        contentRefreshTask?.cancel()
    }

    // MARK: - 内容变化 → 局部重建（F06）

    /// 需要随内容变化重建的 tab：只重建受影响的那个，不动整棵树。
    private enum CarPlayContentTab: Hashable {
        case favorites
        case playlists
    }

    private func installContentObservers() {
        removeContentObservers()
        let center = NotificationCenter.default
        contentObserverTokens.values = [
            center.addObserver(forName: .favoritesChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleContentRefresh(.favorites) }
            },
            center.addObserver(forName: .playlistsChanged, object: nil, queue: .main) { [weak self] _ in
                // 用户智能歌单规则也复用该事件（规则增删同样改变歌单 tab 内容）
                MainActor.assumeIsolated { self?.scheduleContentRefresh(.playlists) }
            },
        ]
    }

    private func removeContentObservers() {
        guard !contentObserverTokens.values.isEmpty else { return }
        for token in contentObserverTokens.values {
            NotificationCenter.default.removeObserver(token)
        }
        contentObserverTokens.values.removeAll()
        contentRefreshTask?.cancel()
        contentRefreshTask = nil
        pendingContentTabs.removeAll()
    }

    /// 去抖：一次批量收藏 / 导入的 N 条通知只重建一次（模板重建有闪烁成本）。
    private func scheduleContentRefresh(_ tab: CarPlayContentTab) {
        pendingContentTabs.insert(tab)
        contentRefreshTask?.cancel()
        contentRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            self?.applyPendingContentRefresh()
        }
    }

    private func applyPendingContentRefresh() {
        guard let tabBarTemplate, !pendingContentTabs.isEmpty else {
            pendingContentTabs.removeAll()
            return
        }
        let tabs = pendingContentTabs
        pendingContentTabs.removeAll()

        if tabs.contains(.favorites) {
            favoritesTemplate = createFavoritesTab()
        }
        if tabs.contains(.playlists) {
            playlistsTemplate = createPlaylistsTab()
        }
        // 顺序与 didConnect 一致；未重建的 tab 复用原实例（选中态 / 滚动位置不丢）
        let oldTemplates = tabBarTemplate.templates
        let previousSelection = tabBarTemplate.selectedTemplate
        let templates: [CPTemplate] = [allSongsTemplate, favoritesTemplate, playlistsTemplate, browseTemplate]
            .compactMap { $0 }
        tabBarTemplate.updateTemplates(templates)
        // 被重建的恰好是当前 tab 时，系统会跳回第一个 tab → 按原位置选回新模板
        if let previousSelection,
           !templates.contains(where: { $0 === previousSelection }),
           let index = oldTemplates.firstIndex(where: { $0 === previousSelection }),
           templates.indices.contains(index) {
            tabBarTemplate.select(templates[index])
        }
    }

    private func loadInitialCarPlayData() {
        artistNameCache = (try? DatabaseManager.shared.getAllArtistNamesById()) ?? [:]
        allSongsTotal = (try? DatabaseManager.shared.getTrackCount(excludingFormats: incompatibleFormats)) ?? 0
        allSongsTracks = (try? DatabaseManager.shared.getTracksPaginated(
            limit: carPlayPageSize,
            offset: 0,
            excludingFormats: incompatibleFormats
        )) ?? []
        allSongsOffset = allSongsTracks.count
    }

    // MARK: - Tab Creation

    private func createAllSongsTab() -> CPListTemplate {
        let template = CPListTemplate(title: Localized.allSongs, sections: [buildAllSongsSection()])
        template.tabImage = UIImage(systemName: "music.note")
        addNowPlayingButton(to: template)
        return template
    }

    private func buildAllSongsSection() -> CPListSection {
        let visibleIds = Array(allSongsTracks.prefix(maxArtworkItems)).map { $0.stableId }
        let prefetchIds = Array(allSongsTracks.dropFirst(maxArtworkItems).prefix(20)).map { $0.stableId }
        ArtworkManager.shared.updateVisibleArtworkWindow(visibleTrackIds: visibleIds, prefetchTrackIds: prefetchIds)

        var items: [CPListItem] = allSongsTracks.enumerated().map { index, track in
            let item = CPListItem(text: track.title, detailText: getArtistName(for: track))
            configureArtwork(for: item, track: track, index: index)

            item.handler = { [weak self] _, completion in
                guard let self else {
                    completion()
                    return
                }

                Task {
                    let queue = self.queueForAllSongs(startingAt: index)
                    await AppCoordinator.shared.playTrack(track, queue: queue)
                }
                completion()
            }

            return item
        }

        if allSongsOffset < allSongsTotal {
            let remaining = allSongsTotal - allSongsOffset
            let loadMoreItem = CPListItem(text: "Load More", detailText: "\(remaining) remaining")
            loadMoreItem.handler = { [weak self] _, completion in
                self?.loadMoreAllSongs()
                completion()
            }
            items.append(loadMoreItem)
        }

        return CPListSection(items: items)
    }

    private func loadMoreAllSongs() {
        guard allSongsOffset < allSongsTotal else { return }

        let nextTracks = (try? DatabaseManager.shared.getTracksPaginated(
            limit: carPlayPageSize,
            offset: allSongsOffset,
            excludingFormats: incompatibleFormats
        )) ?? []

        guard !nextTracks.isEmpty else { return }

        allSongsTracks.append(contentsOf: nextTracks)
        allSongsOffset += nextTracks.count
        allSongsTemplate?.updateSections([buildAllSongsSection()])
    }

    private func createFavoritesTab() -> CPListTemplate {
        let likedTracks = (try? DatabaseManager.shared.getFavoriteTracks(excludingFormats: incompatibleFormats)) ?? []

        let items = makeSongItems(from: likedTracks)

        let template = CPListTemplate(title: Localized.likedSongs, sections: [CPListSection(items: items)])
        template.tabImage = UIImage(systemName: "heart.fill")
        addNowPlayingButton(to: template)
        return template
    }

    private func createPlaylistsTab() -> CPListTemplate {
        let playlists = (try? AppCoordinator.shared.databaseManager.getAllPlaylists()) ?? []

        let playlistItems: [CPListItem] = playlists.map { playlist in
            let tracks = getCompatibleTracks(for: playlist)
            let item = CPListItem(text: playlist.title, detailText: Localized.songsCountOnly(tracks.count))
            configurePlaylistArtwork(for: item, playlist: playlist, tracks: tracks)
            item.handler = { [weak self] _, completion in
                self?.showPlaylistDetail(playlist: playlist)
                completion()
            }
            return item
        }

        // 自动歌单区（与 App 内歌单页同序置顶）；空区不出现，两区都空时保留原有空态。
        let smartSnapshot = makeSmartPlaylistSnapshot()
        let smartItems = smartPlaylistItems(from: smartSnapshot)
        var sections: [CPListSection] = []
        if !smartItems.isEmpty {
            sections.append(
                CPListSection(
                    items: smartItems,
                    header: "mac_sidebar_smart_playlists".localized,
                    sectionIndexTitle: nil
                )
            )
        }
        if !playlistItems.isEmpty {
            sections.append(
                CPListSection(
                    items: playlistItems,
                    header: "mac_sidebar_my_playlists".localized,
                    sectionIndexTitle: nil
                )
            )
        }
        if sections.isEmpty {
            sections = [CPListSection(items: [])]
        }

        let template = CPListTemplate(title: Localized.playlists, sections: sections)
        template.tabImage = UIImage(systemName: "music.note.list")
        addNowPlayingButton(to: template)
        return template
    }

    private func createBrowseTab() -> CPListTemplate {
        let artistsItem = CPListItem(text: Localized.artists, detailText: Localized.browseByArtist)
        artistsItem.handler = { [weak self] _, completion in
            self?.showArtists()
            completion()
        }

        let albumsItem = CPListItem(text: Localized.albums, detailText: Localized.browseByAlbum)
        albumsItem.handler = { [weak self] _, completion in
            self?.showAlbums()
            completion()
        }

        let template = CPListTemplate(title: Localized.browse, sections: [CPListSection(items: [artistsItem, albumsItem])])
        template.tabImage = UIImage(systemName: "magnifyingglass")
        addNowPlayingButton(to: template)
        return template
    }

    // MARK: - Navigation Methods

    private func showPlaylistDetail(playlist: Playlist) {
        let tracks = getCompatibleTracks(for: playlist)

        let songItems = makeSongItems(from: tracks)

        interfaceController?.pushTemplate(
            CPListTemplate(title: playlist.title, sections: [CPListSection(items: songItems)]),
            animated: true,
            completion: nil
        )
    }

    private func showArtists() {
        let artists = (try? AppCoordinator.shared.databaseManager.getAllArtists()) ?? []

        let artistItems: [CPListItem] = artists.map { artist in
            let item = CPListItem(text: artist.name, detailText: Localized.artist)
            item.handler = { [weak self] _, completion in
                self?.showArtistDetail(artist: artist)
                completion()
            }
            return item
        }

        interfaceController?.pushTemplate(
            CPListTemplate(title: Localized.artists, sections: [CPListSection(items: artistItems)]),
            animated: true,
            completion: nil
        )
    }

    private func showArtistDetail(artist: Artist) {
        guard let artistId = artist.id else { return }

        let tracks = ((try? AppCoordinator.shared.databaseManager.getTracksByArtistId(artistId)) ?? [])
            .filter(isCompatible)

        let songItems = makeSongItems(from: tracks)

        interfaceController?.pushTemplate(
            CPListTemplate(title: artist.name, sections: [CPListSection(items: songItems)]),
            animated: true,
            completion: nil
        )
    }

    private func showAlbums() {
        let albums = (try? AppCoordinator.shared.getAllAlbums()) ?? []

        let albumItems: [CPListItem] = albums.map { album in
            let item = CPListItem(text: album.title, detailText: getArtistNameForAlbum(album))
            configureAlbumArtwork(for: item, album: album)
            item.handler = { [weak self] _, completion in
                self?.showAlbumDetail(album: album)
                completion()
            }
            return item
        }

        interfaceController?.pushTemplate(
            CPListTemplate(title: Localized.albums, sections: [CPListSection(items: albumItems)]),
            animated: true,
            completion: nil
        )
    }

    private func showAlbumDetail(album: Album) {
        guard let albumId = album.id else { return }

        let tracks = ((try? AppCoordinator.shared.databaseManager.getTracksByAlbumId(albumId)) ?? [])
            .filter(isCompatible)
            .sorted {
                let disc0 = $0.discNo ?? 1
                let disc1 = $1.discNo ?? 1
                if disc0 != disc1 { return disc0 < disc1 }
                return ($0.trackNo ?? 0) < ($1.trackNo ?? 0)
            }

        let songItems = makeSongItems(from: tracks)

        interfaceController?.pushTemplate(
            CPListTemplate(title: album.title, sections: [CPListSection(items: songItems)]),
            animated: true,
            completion: nil
        )
    }

    /// 曲目列表行（歌单 / 专辑 / 歌手 / 收藏 / 自动歌单共用）：
    /// 曲名走显示归一（displayTitle），歌手走现有 displayName 查询，点击从该行起播。
    func makeSongItems(from tracks: [Track]) -> [CPListItem] {
        tracks.enumerated().map { index, track in
            let item = CPListItem(text: track.displayTitle, detailText: getArtistName(for: track))
            configureArtwork(for: item, track: track, index: index)
            item.handler = { _, completion in
                Task {
                    let queue = self.forwardQueue(from: tracks, startingAt: index)
                    await AppCoordinator.shared.playTrack(track, queue: queue)
                }
                completion()
            }
            return item
        }
    }

    private func configureArtwork(for item: CPListItem, track: Track, index _: Int) {
        item.setImage(createPlaceholderImage())
        Task { @MainActor in
            if let artwork = await ArtworkManager.shared.getArtwork(for: track) {
                item.setImage(resizeImageForCarPlay(artwork, rounded: true))
            }
        }
    }

    private func configureAlbumArtwork(for item: CPListItem, album: Album) {
        item.setImage(createPlaceholderImage(systemName: "opticaldisc.fill"))
        Task { @MainActor in
            guard let albumId = album.id,
                  let firstTrack = ((try? DatabaseManager.shared.getTracksByAlbumId(albumId)) ?? []).first(where: isCompatible),
                  let artwork = await ArtworkManager.shared.getArtwork(for: firstTrack) else {
                return
            }

            item.setImage(resizeImageForCarPlay(artwork, rounded: true))
        }
    }

    private func configurePlaylistArtwork(for item: CPListItem, playlist: Playlist, tracks: [Track]) {
        item.setImage(createPlaceholderImage(systemName: "music.note.list"))

        Task { @MainActor in
            if let customCover = loadCustomPlaylistCover(for: playlist) {
                item.setImage(resizeImageForCarPlay(customCover, rounded: true))
                return
            }

            if let collage = await loadPlaylistCollageArtwork(from: tracks) {
                item.setImage(collage)
            }
        }
    }

    private func getArtistName(for track: Track) -> String {
        if let displayName = try? DatabaseManager.shared.getArtistDisplayName(
            forTrackStableId: track.stableId,
            fallbackArtistId: track.artistId
        ) {
            return displayName
        }

        guard let artistId = track.artistId else { return "" }
        return artistNameCache[artistId] ?? ""
    }

    private func getArtistNameForAlbum(_ album: Album) -> String {
        if let albumArtist = album.albumArtist, !albumArtist.isEmpty {
            return albumArtist
        }

        guard let artistId = album.artistId else { return "" }
        return artistNameCache[artistId] ?? ""
    }
}

// MARK: - 播放页可见性

extension CarPlaySceneDelegate: CPInterfaceControllerDelegate {
    /// 播放页模板进入屏幕 → 恢复 2s tick 刷新并立刻补一帧
    func templateWillAppear(_ aTemplate: CPTemplate, animated: Bool) {
        guard aTemplate === playerPageController?.template else { return }
        playerPageController?.setVisible(true)
    }

    /// 播放页模板离开屏幕（返回 Tab / 被别的模板盖住）→ 停掉 tick 的 UI 更新
    func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        guard aTemplate === playerPageController?.template else { return }
        playerPageController?.setVisible(false)
    }
}

/// 观察者 token 容器：`deinit` 是 nonisolated，`[NSObjectProtocol]` 非 Sendable
/// 不能直接从隔离属性读；容器本身只在主线程增删（与回调节奏一致）。
private final class CarPlayObserverTokens: @unchecked Sendable {
    var values: [NSObjectProtocol] = []
}
