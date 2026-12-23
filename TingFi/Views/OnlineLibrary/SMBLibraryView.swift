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

    // 列表体验（SMB-3）：筛选 / 排序 / 视图 / 定位；排序与视图偏好用 @AppStorage（smb 前缀 key）
    @State var filter = RemoteEntryFilter()
    @State var locateRequestID = 0
    @AppStorage("smbLibraryViewMode") var viewMode: RemoteEntryViewMode = .list
    @AppStorage("smbLibrarySortField") var sortFieldRaw = RemoteEntrySortField.name.rawValue
    @AppStorage("smbLibrarySortDirection") var sortDirectionRaw = RemoteEntrySortDirection.ascending.rawValue

    #if os(macOS)
        @State var showFilterNamePrompt = false
        @State var filterNameDraft = ""
    #endif

    init(server: SMBServer) {
        _model = State(initialValue: SMBBrowserModel(server: server))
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
            .frame(minWidth: 560, minHeight: 420)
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
            let cell = Button {
                activateEntry(entry)
            } label: {
                smbGridCellContent(entry, isSelected: false)
            }
            .buttonStyle(.plain)

            if SMBEntryMenuPolicy.actions(for: entry).isEmpty {
                cell
            } else {
                cell.contextMenu {
                    smbMenu(for: entry)
                }
            }
        }

        @ViewBuilder
        private func row(for entry: SMBEntry) -> some View {
            switch entry.kind {
            case .directory:
                Button {
                    Task { await model.open(entry) }
                } label: {
                    folderRow(entry: entry)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    smbMenu(for: entry)
                }
            case .audio:
                Button {
                    model.play(entry, engine: playerEngine)
                } label: {
                    audioRow(entry: entry, state: model.rowState(for: entry))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    smbMenu(for: entry)
                }
            case .other:
                otherFileRow(entry: entry)
            }
        }
    #endif

    // MARK: - 右键 / 长按菜单（macOS / iOS 共用判据与文案）

    @ViewBuilder
    func smbMenu(for entry: SMBEntry) -> some View {
        let actions = SMBEntryMenuPolicy.actions(for: entry)
        if actions.contains(.play) {
            Button {
                model.play(entry, engine: playerEngine)
            } label: {
                Label(SMBStrings.playMenu, systemImage: "play.fill")
            }
        }
        if actions.contains(.playNext) {
            Button {
                model.playNext(entry, engine: playerEngine)
            } label: {
                Label(SMBStrings.playNextMenu, systemImage: "text.line.first.and.arrowtriangle.forward")
            }
        }
        if actions.contains(.open) {
            Button {
                Task { await model.open(entry) }
            } label: {
                Label(SMBStrings.openMenu, systemImage: "folder")
            }
        }
    }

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

    /// 展示用 Track：已入库命中库行；未入库按 SMBIdentity 唯一工厂构造（仅供封面/元数据展示）。
    func displayTrack(for entry: SMBEntry) -> Track? {
        if let library = model.libraryTrack(for: entry) { return library }
        guard entry.kind == .audio else { return nil }
        return RemoteLibraryDisplayTrack.smbTrack(
            entry: entry,
            server: model.server,
            directory: model.currentPath,
            baseURL: model.baseURL
        )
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

    func folderRow(entry: SMBEntry) -> some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: "folder.fill")
                .foregroundColor(appAccentColor)
                .font(.system(size: DesignTokens.font20))
                .frame(width: DesignTokens.space24)
            Text(entry.name)
                .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
    }

    func otherFileRow(entry: SMBEntry) -> some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: "doc")
                .foregroundColor(.secondary)
                .font(.system(size: DesignTokens.font20))
                .frame(width: DesignTokens.space24)
            Text(entry.name)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
        }
    }

    func audioRow(entry: SMBEntry, state: SMBBrowserModel.RowState?) -> some View {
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
                    Text(RemoteLibraryDisplayMetadata.title(for: track, fallbackName: entry.name))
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
                    downloadProgressRow(state: state)
                        .padding(.leading, DesignTokens.space32)
                } else if let message = state.errorMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.leading, DesignTokens.space32)
                }
            }
        }
        .contentShape(Rectangle())
    }

    func downloadProgressRow(state: SMBBrowserModel.RowState) -> some View {
        HStack(spacing: DesignTokens.space8) {
            ProgressView(
                value: Double(state.downloadedBytes),
                total: Double(max(state.totalBytes ?? state.downloadedBytes, 1))
            )
            .controlSize(.small)
            Button(SMBStrings.cancelDownload) {
                model.cancelPlayback()
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundColor(.secondary)
        }
    }

    // MARK: - 网格单元格（macOS / iOS 共用视觉）

    func smbGridCellContent(_ entry: SMBEntry, isSelected: Bool) -> some View {
        let isActive = isActiveEntry(entry)
        let state = model.rowState(for: entry)
        let artworkTrack: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
        return VStack(alignment: .leading, spacing: DesignTokens.space6) {
            ZStack(alignment: .bottomLeading) {
                if let artworkTrack {
                    RemoteLibraryArtworkFill(track: artworkTrack, cornerRadius: DesignTokens.radius8)
                } else {
                    RoundedRectangle(cornerRadius: DesignTokens.radius8, style: .continuous)
                        .fill(Color.secondary.opacity(0.12))
                    Image(systemName: iconName(for: entry))
                        .font(.system(size: DesignTokens.font32))
                        .foregroundColor(iconColor(for: entry))
                }
                if isActive {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption2)
                        .foregroundColor(appAccentColor)
                        .padding(DesignTokens.space6)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            Text(artworkTrack != nil
                ? RemoteLibraryDisplayMetadata.title(for: artworkTrack, fallbackName: entry.name)
                : entry.name)
                .font(.callout)
                .fontWeight(isActive ? .semibold : .regular)
                .foregroundColor(titleColor(for: entry, isActive: isActive))
                .lineLimit(2)
            if let state {
                if state.isDownloading {
                    HStack(spacing: DesignTokens.space6) {
                        ProgressView(
                            value: Double(state.downloadedBytes),
                            total: Double(max(state.totalBytes ?? state.downloadedBytes, 1))
                        )
                        .controlSize(.small)
                        Button(SMBStrings.cancelDownload) {
                            model.cancelPlayback()
                        }
                        .buttonStyle(.plain)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    }
                } else if let message = state.errorMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(1)
                }
            }
        }
        .padding(DesignTokens.space8)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius10, style: .continuous)
                .fill(isSelected ? appAccentColor.opacity(0.14) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius10, style: .continuous)
                .stroke(isSelected ? appAccentColor.opacity(0.6) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    // MARK: - 行视觉口径（列表 / 网格共用）

    func iconName(for entry: SMBEntry) -> String {
        switch entry.kind {
        case .directory: return "folder.fill"
        case .audio: return "music.note"
        case .other: return "doc"
        }
    }

    func iconColor(for entry: SMBEntry) -> Color {
        switch entry.kind {
        case .directory: return appAccentColor
        case .audio: return appAccentColor
        case .other: return .secondary
        }
    }

    func titleColor(for entry: SMBEntry, isActive: Bool) -> Color {
        if isActive { return appAccentColor }
        return entry.kind == .other ? .secondary : .primary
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
