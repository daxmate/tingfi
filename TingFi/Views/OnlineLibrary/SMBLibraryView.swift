//
//  SMBLibraryView.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 / SMB-3 · 浏览页（双端浏览闭环，2026-12-22）。
//
//  - 面包屑 + 上行 + 刷新 + 当前路径；目录点按/双击进入；音频点按/双击下载缓存并播放。
//  - 行内显示下载进度 / 取消 / 错误；当前播放行强调色（stableId == 播放中 Track.stableId）。
//  - iOS 走 List（沿用 SMB 设置页毛玻璃背景）或网格；音频/目录长按菜单「播放 / 下一首播放 / 打开」。
//  - macOS 列表体验在 SMBLibraryView+MacList.swift / +MacToolbar.swift
//    （Table 单击选中 / 双击 primaryAction；工具条：定位 / 筛选 / 排序 / 列表·网格；右键菜单）。
//  - 队列只含当前曲（见 SMBBrowserModel.play）；下一首播放只 engine.insertNext，不另写播放实现。
//  - 筛选 / 排序 / 视图模式复用 RemoteEntryListModel.swift 共享纯逻辑（目录恒优先、未知值恒末尾）。
//

import SwiftUI

struct SMBLibraryView: View {
    @Environment(PlayerEngine.self) var playerEngine
    @Environment(\.appAccentColor) var appAccentColor
    @State var model: SMBBrowserModel
    @State var selectedEntries = Set<String>()
    /// 进歌手 / 进专辑路由（Mac 主窗注入；设置窗内嵌浏览不带 → 菜单自动隐藏这两项）
    let onShowArtist: ((Track) -> Void)?
    let onShowAlbum: ((Track) -> Void)?
    #if os(iOS)
        @Environment(AppCoordinator.self) var appCoordinator
        /// iOS 加入歌单 sheet（复用既有 PlaylistSelectionView）
        @State var playlistSelection: SMBPlaylistSelection?
    #endif

    // 列表体验（SMB-3）：筛选 / 排序 / 视图 / 定位；排序与视图偏好用 @AppStorage（smb 前缀 key）
    @State var filter = RemoteEntryFilter()
    @State var locateRequestID = 0
    @AppStorage("smbLibraryViewMode") var viewMode: RemoteEntryViewMode = .list
    @AppStorage("smbLibrarySortField") var sortFieldRaw = RemoteEntrySortField.name.rawValue
    @AppStorage("smbLibrarySortDirection") var sortDirectionRaw = RemoteEntrySortDirection.ascending.rawValue

    #if os(macOS)
        @State var showFilterNamePrompt = false
        @State var filterNameDraft = ""
        /// 曲目右键菜单状态（已入库条目复用 MacTrackContextMenuContent 唯一宿子）
        @State var menu = MacTrackMenuModel()
    #endif

    init(
        server: SMBServer,
        onShowArtist: ((Track) -> Void)? = nil,
        onShowAlbum: ((Track) -> Void)? = nil
    ) {
        _model = State(initialValue: SMBBrowserModel(server: server))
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
        #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    #if os(iOS)
                        smbViewModePicker
                    #endif
                    Button {
                        Task { await model.reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.isLoading)
                    .accessibilityLabel(SMBStrings.refresh)
                }
            }
            .task { await model.connectAndLoad() }
            .onDisappear { model.cancelPlayback() }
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

    // MARK: - iOS 列表 / 网格

    #if os(iOS)
        @ViewBuilder
        private var iOSBody: some View {
            Group {
                if viewMode == .list {
                    iOSList
                } else {
                    iOSGrid
                }
            }
            .overlay {
                if model.isLoading, model.entries.isEmpty {
                    ProgressView()
                }
            }
        }

        private var iOSList: some View {
            List {
                Section {
                    breadcrumb
                    librarySection
                    if let error = model.error {
                        errorBanner(error)
                    }
                }
                .glassClearRowBackground()

                Section {
                    if displayedEntries.isEmpty, !model.isLoading {
                        Text(filter.isEmpty ? SMBStrings.emptyFolder : SMBStrings.filterEmptyTitle)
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
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
        }

        private var iOSGrid: some View {
            ScrollView {
                if displayedEntries.isEmpty, !model.isLoading {
                    VStack(spacing: DesignTokens.space12) {
                        Image(systemName: filter.isEmpty ? "folder" : "line.3.horizontal.decrease.circle")
                            .font(.system(size: DesignTokens.font32))
                            .foregroundColor(.secondary)
                        Text(filter.isEmpty ? SMBStrings.emptyFolder : SMBStrings.filterEmptyTitle)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: SMBListMetrics.gridEmptyMinHeight)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: SMBListMetrics.gridMinWidth), spacing: DesignTokens.space12),
                        ],
                        spacing: DesignTokens.space12
                    ) {
                        ForEach(displayedEntries) { entry in
                            iOSGridItem(entry)
                        }
                    }
                    .padding(DesignTokens.space12)
                }
            }
            .background {
                ArtworkGlassScreenBackground {
                    ScreenSpecificBackgroundView(screen: .library)
                }
            }
        }

        @ViewBuilder
        private func iOSGridItem(_ entry: SMBEntry) -> some View {
            let rowModel = model.remoteRow(for: entry)
            let cell = Button {
                activateEntry(entry)
            } label: {
                RemoteLibraryGridCell(
                    row: rowModel,
                    isActive: isActiveEntry(entry),
                    isSelected: false,
                    accentColor: appAccentColor,
                    onCancelDownload: { model.cancelPlayback() }
                )
            }
            .buttonStyle(.plain)

            if rowModel.hasMenu {
                cell.contextMenu {
                    iosMenu(for: entry, row: rowModel)
                }
            } else {
                cell
            }
        }

        @ViewBuilder
        private func row(for entry: SMBEntry) -> some View {
            let rowModel = model.remoteRow(for: entry)
            let label = RemoteLibraryListRow(
                row: rowModel,
                isActive: isActiveEntry(entry),
                accentColor: appAccentColor,
                onCancelDownload: { model.cancelPlayback() }
            )
            switch entry.kind {
            case .directory:
                Button {
                    Task { await model.open(entry) }
                } label: {
                    label
                }
                .buttonStyle(.plain)
                .contextMenu {
                    iosMenu(for: entry, row: rowModel)
                }
            case .audio:
                Button {
                    model.play(entry, engine: playerEngine)
                } label: {
                    label
                }
                .buttonStyle(.plain)
                .contextMenu {
                    iosMenu(for: entry, row: rowModel)
                }
            case .other:
                label
            }
        }

        private func iosMenu(for entry: SMBEntry, row: RemoteLibraryRowModel) -> some View {
            let track = model.libraryTrack(for: entry)
            return RemoteLibraryIOSMenuContent(
                row: row,
                onPlay: { model.play(entry, engine: playerEngine) },
                onPlayNext: { model.playNext(entry, engine: playerEngine) },
                onOpen: { Task { await model.open(entry) } },
                onScrape: nil,
                onFavorite: { if let track { toggleFavorite(track) } },
                onAddToPlaylist: { if let track { playlistSelection = SMBPlaylistSelection(track: track) } }
            )
        }

        private func toggleFavorite(_ track: Track) {
            do {
                try appCoordinator.toggleFavorite(trackStableId: track.stableId)
            } catch {
                AppLog.error(.ui, "❌ SMBLibraryView toggleFavorite failed: \(error)")
            }
        }
    #endif

    // MARK: - 入库目录（rootPath 在服务器设置里选；浏览页不加设为 / 取消入库按钮）

    var librarySection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack(spacing: DesignTokens.space8) {
                Image(systemName: "internaldrive")
                    .foregroundColor(.secondary)
                if model.libraryIndexEnabled {
                    Text(SMBStrings.libraryRootStatusOn(path: model.server.rootPath))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        model.refreshLibraryIndex()
                    } label: {
                        Label(SMBStrings.libraryRefresh, systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isLibraryIndexing)
                } else {
                    Text(SMBStrings.libraryRootStatusOff)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if model.isLibraryIndexing {
                HStack(spacing: DesignTokens.space8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(SMBStrings.libraryIndexing)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if let summary = model.indexSummary {
                Text(SMBStrings.librarySummary(
                    inserted: summary.inserted,
                    updated: summary.updated,
                    deleted: summary.deleted
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
            if let key = model.indexErrorKey {
                Text(SMBStrings.message(for: key))
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
    }

    // MARK: - 共用部件

    var breadcrumb: some View {
        HStack(spacing: DesignTokens.space8) {
            Button {
                Task { await model.goUp() }
            } label: {
                Label(SMBStrings.up, systemImage: "chevron.up")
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

    func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .font(.callout)
            Spacer()
            Button(SMBStrings.cancel) { model.clearError() }
                .buttonStyle(.plain)
                .font(.caption)
        }
    }

    func isActiveEntry(_ entry: SMBEntry) -> Bool {
        guard let activeID = playerEngine.currentTrack?.stableId,
              let stableID = model.stableID(for: entry)
        else { return false }
        return stableID == activeID
    }

    func activateEntry(_ entry: SMBEntry) {
        switch entry.kind {
        case .directory:
            Task { await model.open(entry) }
        case .audio:
            model.play(entry, engine: playerEngine)
        case .other:
            break
        }
    }

    // MARK: - 派生列表（筛选 + 排序；与 WebDAV 共用 RemoteEntryListModel 判据）

    var sortSpec: RemoteEntrySortSpec {
        RemoteEntrySortSpec(
            field: RemoteEntrySortField(rawValue: sortFieldRaw) ?? .name,
            direction: RemoteEntrySortDirection(rawValue: sortDirectionRaw) ?? .ascending
        )
    }

    var displayedEntries: [SMBEntry] {
        RemoteEntrySorting.displayed(model.entries, filter: filter, sort: sortSpec)
    }

    var displayedRows: [RemoteLibraryRowModel] {
        displayedEntries.map { model.remoteRow(for: $0) }
    }

    var smbViewModePicker: some View {
        Picker("", selection: $viewMode) {
            Image(systemName: "list.bullet")
                .tag(RemoteEntryViewMode.list)
                .accessibilityLabel(SMBStrings.viewList)
            Image(systemName: "square.grid.2x2")
                .tag(RemoteEntryViewMode.grid)
                .accessibilityLabel(SMBStrings.viewGrid)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// iOS 加入歌单 sheet 的 item 包装（Track 在 iOS target 不保证 Identifiable）。
#if os(iOS)
    struct SMBPlaylistSelection: Identifiable {
        let id = UUID()
        let track: Track
    }
#endif

/// 浏览页列表 / 网格布局量值（集中声明，避免魔法数字散进各列）。
enum SMBListMetrics {
    static let artworkSize: CGFloat = 28
    static let artworkCornerRadius: CGFloat = DesignTokens.radius4
    static let nameMinWidth: CGFloat = 220
    static let nameIdealWidth: CGFloat = 340
    static let sizeMinWidth: CGFloat = 72
    static let sizeIdealWidth: CGFloat = 88
    static let sizeMaxWidth: CGFloat = 110
    static let modifiedMinWidth: CGFloat = 120
    static let modifiedIdealWidth: CGFloat = 150
    static let modifiedMaxWidth: CGFloat = 190
    static let gridMinWidth: CGFloat = 140
    static let gridEmptyMinHeight: CGFloat = 240
    static let filterSheetMinWidth: CGFloat = 320
}
