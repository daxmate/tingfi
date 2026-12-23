//
//  WebDAVLibraryView.swift
//  TingFi
//
//  网络曲库 T1 一期 · 远程浏览页（双端最小可用，2026-12-11）。
//
//  - 列目录（目录 / 音频文件；服务端已按名称排序），上行 + 刷新。
//  - 点音频 = 下载到本地缓存后交给既有播放入口；队列 = 当前目录音频列表。
//  - 下载中显示进度 + 取消；失败按 401 / 404 / 超时 / 空间不足分类提示。
//  - 刮削写回（2026-12-22）：音频行菜单「刮削…」→ 候选选择 sheet → 写标签并写回服务器；
//    工具栏「批量刮削」→ 当前目录整批进度/结果 sheet（遵循 scrapingBatchEnabled）。
//  - 列表体验对齐本地曲库（2026-12-22）：macOS 用 Table（单击选中 / 双击播放，见
//    WebDAVLibraryView+MacList.swift）；顶部工具条（定位 / 筛选 / 排序 / 列表·网格）；
//    已入库条目复用本地曲目右键菜单；iOS 保持 List 点按习惯 + 长按菜单 / 视觉同步。
//

import SwiftUI

struct WebDAVLibraryView: View {
    @Environment(PlayerEngine.self) var playerEngine
    @Environment(\.appAccentColor) var appAccentColor
    #if os(iOS)
        @Environment(AppCoordinator.self) private var appCoordinator
    #endif
    @State var model: WebDAVBrowserModel
    let cacheRoot: URL
    @State var scrapeSelection: WebDAVScrapeSelection?
    @State private var batchRequest: WebDAVScrapeBatchRequest?

    // 列表体验对齐（筛选 / 排序 / 视图 / 选中 / 定位）——跨文件分片可见
    @State var filter = WebDAVEntryFilter()
    @State var selectedEntries = Set<String>()
    @State var locateRequestID = 0
    @AppStorage("webdavLibraryViewMode") var viewMode: WebDAVLibraryViewMode = .list
    @AppStorage("webdavLibrarySortField") var sortFieldRaw = WebDAVEntrySortField.name.rawValue
    @AppStorage("webdavLibrarySortDirection") var sortDirectionRaw = WebDAVEntrySortDirection.ascending.rawValue

    #if os(macOS)
        /// 曲目右键菜单状态（已入库条目复用 MacTrackContextMenuContent 的唯一宿主）
        @State var menu = MacTrackMenuModel()
        @State var showFilterNamePrompt = false
        @State var filterNameDraft = ""
    #endif
    #if os(iOS)
        /// iOS 加入歌单 sheet（复用既有 PlaylistSelectionView）
        @State private var playlistSelection: WebDAVPlaylistSelection?
    #endif

    /// 进歌手 / 进专辑路由（Mac 主窗注入；设置窗内嵌浏览不带 → 菜单自动隐藏这两项）
    let onShowArtist: ((Track) -> Void)?
    let onShowAlbum: ((Track) -> Void)?

    init(
        server: WebDAVServer,
        settings: WebDAVSettings,
        cache: WebDAVCacheStore,
        onShowArtist: ((Track) -> Void)? = nil,
        onShowAlbum: ((Track) -> Void)? = nil
    ) {
        _model = State(
            initialValue: WebDAVBrowserModel(
                server: server,
                settings: settings,
                cache: cache
            )
        )
        cacheRoot = cache.rootURL
        self.onShowArtist = onShowArtist
        self.onShowAlbum = onShowAlbum
    }

    var body: some View {
        Group {
            #if os(macOS)
                macBody
            #else
                iOSBody
            #endif
        }
        .navigationTitle(model.displayPath)
        #if os(iOS)
            // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
        #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if model.libraryIndexEnabled {
                        Button {
                            model.refreshLibraryIndex()
                        } label: {
                            Label(WebDAVStrings.libraryRefresh, systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(model.isLibraryIndexing)
                    }
                    if batchScrapeEnabled, !WebDAVPath.audioFiles(in: model.entries).isEmpty {
                        Button {
                            batchRequest = WebDAVScrapeBatchRequest()
                        } label: {
                            Label(WebDAVStrings.scrapeBatch, systemImage: "sparkles")
                        }
                    }
                    Button {
                        Task { await model.reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.isLoading)
                }
            }
            .overlay {
                if model.isLoading, model.entries.isEmpty {
                    ProgressView()
                }
            }
            .task { await model.connectAndLoad() }
            .onDisappear { model.cancelPlayback() }
            .macGlassSheet(item: $scrapeSelection) { selection in
                WebDAVScrapeSheet(model: model, entry: selection.entry)
            }
            .macGlassSheet(item: $batchRequest) { _ in
                WebDAVScrapeBatchSheet(model: model)
            }
        #if os(macOS)
            .macTrackMenu(menu)
            .frame(minWidth: 560, minHeight: 420)
        #endif
        #if os(iOS)
            .macGlassSheet(item: $playlistSelection) { selection in
                PlaylistSelectionView(track: selection.track)
        }
        #endif
    }

    // MARK: - iOS 列表（保持 List 点按播放；长按菜单与 macOS 同一套可用项判据）

    #if os(iOS)
        private var iOSBody: some View {
            List {
                Section {
                    breadcrumb
                    librarySection
                }
                .glassClearRowBackground()

                if let errorKey = model.errorKey {
                    Section {
                        errorBanner(errorKey)
                    }
                    .glassClearRowBackground()
                }

                Section {
                    if displayedEntries.isEmpty, !model.isLoading {
                        Text(filter.isEmpty ? WebDAVStrings.emptyFolder : WebDAVStrings.filterEmptyTitle)
                            .foregroundColor(.secondary)
                            .font(.callout)
                    }
                    ForEach(displayedEntries) { entry in
                        row(for: entry)
                    }
                }
                .glassClearRowBackground()
            }
            .listStyle(.insetGrouped)
            .macSheetGlassListBackground()
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
        }

        @ViewBuilder
        private func row(for entry: WebDAVEntry) -> some View {
            let state = model.rowState(for: entry)
            if entry.isDirectory {
                Button {
                    Task { await model.open(entry) }
                } label: {
                    folderRow(entry: entry)
                }
                .buttonStyle(.plain)
            } else if entry.kind == .audio {
                Button {
                    model.play(entry, engine: playerEngine)
                } label: {
                    audioRow(entry: entry, state: state)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    iosAudioMenu(for: entry)
                }
            } else {
                otherFileRow(entry: entry)
            }
        }

        @ViewBuilder
        private func iosAudioMenu(for entry: WebDAVEntry) -> some View {
            let state = model.libraryState(for: entry)
            let actions = WebDAVEntryMenuPolicy.actions(for: state)
            if actions.contains(.play) {
                Button {
                    model.play(entry, engine: playerEngine)
                } label: {
                    Label(WebDAVStrings.playMenu, systemImage: "play.fill")
                }
            }
            if actions.contains(.playNext) {
                Button {
                    model.playNext(entry, engine: playerEngine)
                } label: {
                    Label(WebDAVStrings.playNextMenu, systemImage: "text.line.first.and.arrowtriangle.forward")
                }
            }
            if actions.contains(.favorite), let track = model.libraryTrack(for: entry) {
                Button {
                    toggleFavorite(track)
                } label: {
                    Label(WebDAVStrings.favoriteMenu, systemImage: "heart")
                }
            }
            if actions.contains(.addToPlaylist), let track = model.libraryTrack(for: entry) {
                Button {
                    playlistSelection = WebDAVPlaylistSelection(track: track)
                } label: {
                    Label(WebDAVStrings.addToPlaylistMenu, systemImage: "rectangle.stack.badge.plus")
                }
            }
            if actions.contains(.scrape) || actions.contains(.editTags) {
                Button {
                    scrapeSelection = WebDAVScrapeSelection(entry: entry)
                } label: {
                    Label(WebDAVStrings.scrapeMenu, systemImage: "sparkles")
                }
            }
            if WebDAVEntryMenuPolicy.showsLibraryHint(for: state) {
                Divider()
                Text(WebDAVStrings.libraryMenuHint)
                    .font(.caption)
            }
        }

        private func toggleFavorite(_ track: Track) {
            do {
                try appCoordinator.toggleFavorite(trackStableId: track.stableId)
            } catch {
                AppLog.error(.ui, "❌ WebDAVLibraryView toggleFavorite failed: \(error)")
            }
        }
    #endif

    // MARK: - 面包屑

    var breadcrumb: some View {
        HStack(spacing: DesignTokens.space8) {
            Button {
                Task { await model.goUp() }
            } label: {
                Label(WebDAVStrings.up, systemImage: "chevron.up")
            }
            .buttonStyle(.plain)
            .disabled(!model.canGoUp)

            Text(model.displayPath)
                .font(.callout)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()
        }
    }

    // MARK: - 入库目录

    /// 当前服务器的入库根目录状态 + 设为入库 / 取消入库 / 刷新进度。
    var librarySection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack(spacing: DesignTokens.space8) {
                Image(systemName: "internaldrive")
                    .foregroundColor(.secondary)
                if model.libraryIndexEnabled {
                    Text(WebDAVStrings.libraryRootStatusOn(path: model.server.libraryRootPath))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(WebDAVStrings.libraryRootClear) {
                        model.setLibraryRoot(nil)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                } else {
                    Text(WebDAVStrings.libraryRootStatusOff)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(WebDAVStrings.libraryRootSet) {
                        model.setLibraryRoot(model.currentPath)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            if model.isLibraryIndexing {
                HStack(spacing: DesignTokens.space8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(WebDAVStrings.libraryIndexing)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if let summary = model.indexSummary {
                Text(WebDAVStrings.librarySummary(
                    inserted: summary.inserted,
                    updated: summary.updated,
                    deleted: summary.deleted
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
            if let key = model.indexErrorKey {
                Text(WebDAVStrings.message(for: key))
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
    }

    func errorBanner(_ errorKey: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(WebDAVStrings.message(for: errorKey))
                .font(.callout)
            Spacer()
            Button(WebDAVStrings.cancel) { model.clearError() }
                .buttonStyle(.plain)
                .font(.caption)
        }
    }

    // MARK: - 行（iOS 视觉；macOS 列单元格见 WebDAVLibraryView+MacList.swift）

    func isActiveEntry(_ entry: WebDAVEntry) -> Bool {
        guard let activeId = playerEngine.currentTrack?.stableId,
              let stableID = model.stableID(for: entry) else { return false }
        return stableID == activeId
    }

    /// 展示用 Track：已入库命中库行；未入库按 WebDAVPlayback 唯一工厂 + 网络身份构造。
    func displayTrack(for entry: WebDAVEntry) -> Track? {
        if let library = model.libraryTrack(for: entry) { return library }
        guard entry.kind == .audio else { return nil }
        let baseURL = try? WebDAVPath.normalizeBaseURL(model.server.serverURL)
        return RemoteLibraryDisplayTrack.webDAVTrack(
            entry: entry,
            server: model.server,
            directory: model.currentPath,
            baseURL: baseURL,
            cacheRoot: cacheRoot
        )
    }

    func folderRow(entry: WebDAVEntry) -> some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: "folder.fill")
                .foregroundColor(appAccentColor)
                .font(.system(size: DesignTokens.font20))
                .frame(width: DesignTokens.space24)
            Text(entry.displayName)
                .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
    }

    func otherFileRow(entry: WebDAVEntry) -> some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: "doc")
                .foregroundColor(.secondary)
                .font(.system(size: DesignTokens.font20))
                .frame(width: DesignTokens.space24)
            Text(entry.displayName)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
        }
    }

    func audioRow(entry: WebDAVEntry, state: WebDAVBrowserModel.RowState?) -> some View {
        let isActive = isActiveEntry(entry)
        let track = displayTrack(for: entry)
        return VStack(alignment: .leading, spacing: DesignTokens.space4) {
            HStack(spacing: DesignTokens.space12) {
                if let track {
                    RemoteLibraryArtworkView(
                        track: track,
                        size: RemoteLibraryArtworkMetrics.listRowSize,
                        cornerRadius: DesignTokens.radius8
                    )
                }
                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    Text(RemoteLibraryDisplayMetadata.title(for: track, fallbackName: entry.displayName))
                        .fontWeight(isActive ? .semibold : .regular)
                        .foregroundColor(isActive ? appAccentColor : .primary)
                        .lineLimit(1)
                    if let artist = RemoteLibraryDisplayMetadata.artistName(for: track) {
                        Text(artist)
                            .font(.subheadline)
                            .foregroundColor(isActive ? appAccentColor.opacity(0.8) : .secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
            }

            if let state {
                if state.isDownloading {
                    HStack(spacing: DesignTokens.space8) {
                        ProgressView(
                            value: Double(state.downloadedBytes),
                            total: Double(max(state.totalBytes ?? state.downloadedBytes, 1))
                        )
                        .controlSize(.small)
                        Button(WebDAVStrings.cancelDownload) {
                            model.cancelPlayback()
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                    .padding(.leading, DesignTokens.space32)
                } else if let errorKey = state.errorKey {
                    Text(WebDAVStrings.message(for: errorKey))
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.leading, DesignTokens.space32)
                }
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - 派生列表（筛选 + 排序；跨平台共享同一纯逻辑入口）

    var sortSpec: WebDAVEntrySortSpec {
        WebDAVEntrySortSpec(
            field: WebDAVEntrySortField(rawValue: sortFieldRaw) ?? .name,
            direction: WebDAVEntrySortDirection(rawValue: sortDirectionRaw) ?? .ascending
        )
    }

    var displayedEntries: [WebDAVEntry] {
        WebDAVEntrySorting.displayed(model.entries, filter: filter, sort: sortSpec)
    }
}

private extension WebDAVLibraryView {
    var batchScrapeEnabled: Bool {
        DeleteSettings.load().scrapingBatchEnabled
    }
}

/// 单曲刮削 sheet 的 item 包装（entry.href 去重保证唯一）。
struct WebDAVScrapeSelection: Identifiable {
    let id = UUID()
    let entry: WebDAVEntry
}

/// 整批刮削 sheet 的 item 包装。
struct WebDAVScrapeBatchRequest: Identifiable {
    let id = UUID()
}

/// iOS 加入歌单 sheet 的 item 包装（Track 在 iOS target 不保证 Identifiable）。
struct WebDAVPlaylistSelection: Identifiable {
    let id = UUID()
    let track: Track
}
