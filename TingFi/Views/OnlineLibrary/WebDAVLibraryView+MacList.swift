//
//  WebDAVLibraryView+MacList.swift
//  TingFi
//
//  macOS 网络曲库浏览页的列表体验（2026-12-22，对齐本地 MacTrackListView）：
//  - Table 原生交互：单击选中、双击播放（primaryAction），隐藏表头 + 工具条排序；
//  - 工具条：定位当前播放 / 筛选 / 排序 / 列表·网格切换；
//  - 当前播放行：标题强调色 + semibold，首列挂 MacTableRowHighlight；
//  - 右键菜单：已入库条目复用 MacTrackContextMenuContent（编辑标签走刮削、无废纸篓）；
//  - 背景：与本地列表同一条 .macGlassListBackground() + MacGlassTableBackdropStripper() 链。
//
//  TingFiMac 专属；iOS 分支不编译（文件整体 #if os(macOS)）。
//

#if os(macOS)
    import SwiftUI

    extension WebDAVLibraryView {
        // MARK: - 页面骨架

        var macBody: some View {
            VStack(spacing: DesignTokens.space0) {
                VStack(alignment: .leading, spacing: DesignTokens.space8) {
                    breadcrumb
                    librarySection
                    if let errorKey = model.errorKey {
                        errorBanner(errorKey)
                    }
                }
                .padding(.horizontal, DesignTokens.space12)
                .padding(.vertical, DesignTokens.space8)
                Divider()
                macToolbarRow
                Divider()
                if viewMode == .list {
                    macTable
                } else {
                    macGrid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .macGlassSheet(isPresented: $showFilterNamePrompt) {
                filterNameSheet
            }
            .onChange(of: model.entries) { _, newEntries in
                // 目录切换后清掉不在当前目录的选中（Table selection 不保留幽灵 id）
                let valid = Set(newEntries.map(\.id))
                selectedEntries.formIntersection(valid)
            }
        }

        /// 名称包含筛选的小 sheet（避免 alert 内嵌 TextField 的样式/识别限制）
        private var filterNameSheet: some View {
            VStack(alignment: .leading, spacing: DesignTokens.space12) {
                Text(WebDAVStrings.filterNameTitle)
                    .font(.headline)
                TextField(
                    "",
                    text: $filterNameDraft,
                    prompt: Text(WebDAVStrings.filterNamePlaceholder)
                )
                .macSettingsGlassField()
                .accessibilityLabel(WebDAVStrings.filterNameTitle)
                .onSubmit { applyFilterName() }
                HStack(spacing: DesignTokens.space8) {
                    Button("filter_clear".localized) {
                        filterNameDraft = ""
                        filter.nameContains = ""
                        showFilterNamePrompt = false
                    }
                    Spacer()
                    Button("cancel".localized) {
                        showFilterNamePrompt = false
                    }
                    Button(WebDAVStrings.filterApply) {
                        applyFilterName()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(DesignTokens.space16)
            .frame(minWidth: WebDAVListMetrics.filterSheetMinWidth)
        }

        private func applyFilterName() {
            filter.nameContains = filterNameDraft
            showFilterNamePrompt = false
        }

        // MARK: - Table（单击选中 / 双击播放）

        private var macTable: some View {
            Table(displayedEntries, selection: $selectedEntries) {
                TableColumn("") { entry in
                    macArtworkCell(entry)
                        // 行选中块写到所在 NSTableRowView（跨列连续，与本地曲库同一实现）
                        .background(
                            MacTableRowHighlight(
                                isActive: isActiveEntry(entry),
                                accent: appAccentColor
                            )
                        )
                }
                .width(MacTrackColumnLayout.artworkColumnWidth)

                TableColumn("") { entry in
                    macNameCell(entry)
                }
                .width(min: MacTrackColumnLayout.titleMinWidth, ideal: MacTrackColumnLayout.titleInitialWidth, max: .infinity)

                TableColumn("") { entry in
                    macArtistCell(entry)
                }
                .width(min: MacTrackColumnLayout.artistMinWidth, ideal: MacTrackColumnLayout.artistInitialWidth, max: .infinity)

                TableColumn("") { entry in
                    macAlbumCell(entry)
                }
                .width(min: MacTrackColumnLayout.albumMinWidth, ideal: MacTrackColumnLayout.albumInitialWidth, max: .infinity)

                TableColumn("") { entry in
                    macDurationCell(entry)
                }
                .width(MacTrackColumnLayout.durationColumnWidth)
            }
            // 表头隐藏（与本地曲库一致：排序入口在工具条「排序」菜单，列头不显示列名）
            .tableColumnHeaders(.hidden)
            .contextMenu(forSelectionType: String.self) { selectedIDs in
                macContextMenu(for: selectedIDs)
            } primaryAction: { selectedIDs in
                guard let id = selectedIDs.first,
                      let entry = displayedEntries.first(where: { $0.id == id }) else { return }
                activateEntry(entry)
            }
            .background(
                MacTableLocateScroller(request: locateRequestID, row: locateRow)
                    .allowsHitTesting(false)
            )
            // 与本地列表同一条背景链：不能去掉，否则列表内容区会透出背后窗口底
            .macGlassListBackground()
            .background(MacGlassTableBackdropStripper())
            .onChange(of: locateRequestID) { _, _ in
                if let activeEntryID {
                    selectedEntries = [activeEntryID]
                }
            }
            .overlay { macEmptyOverlay }
        }

        /// 封面列：音频用 MacArtworkThumbnail（28pt / 圆角 4），目录保持 folder、其它文件保持 doc。
        @ViewBuilder
        private func macArtworkCell(_ entry: WebDAVEntry) -> some View {
            if entry.kind == .audio, let track = displayTrack(for: entry) {
                MacArtworkThumbnail(
                    track: track,
                    size: WebDAVListMetrics.artworkSize,
                    cornerRadius: WebDAVListMetrics.artworkCornerRadius
                )
                .overlay(alignment: .bottomLeading) {
                    if isActiveEntry(entry) {
                        MacPlayingBadge(size: 12)
                            .padding(DesignTokens.space2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                Image(systemName: iconName(for: entry))
                    .foregroundColor(iconColor(for: entry))
                    .font(.system(size: DesignTokens.font20))
                    .frame(width: WebDAVListMetrics.artworkSize, height: WebDAVListMetrics.artworkSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }

        private func macNameCell(_ entry: WebDAVEntry) -> some View {
            let isActive = isActiveEntry(entry)
            let state = model.rowState(for: entry)
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let title = entry.kind == .audio
                ? RemoteLibraryDisplayMetadata.title(for: track, fallbackName: entry.displayName)
                : entry.displayName
            return VStack(alignment: .leading, spacing: DesignTokens.space4) {
                HStack(spacing: DesignTokens.space4) {
                    if let track {
                        NetworkSourceBadge(track: track)
                    }
                    Text(title)
                        .fontWeight(isActive ? .semibold : .medium)
                        .foregroundColor(titleColor(for: entry, isActive: isActive))
                        .lineLimit(1)
                    if entry.isDirectory {
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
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
                    } else if let errorKey = state.errorKey {
                        Text(WebDAVStrings.message(for: errorKey))
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func macArtistCell(_ entry: WebDAVEntry) -> some View {
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let text = RemoteLibraryDisplayMetadata.artistName(for: track) ?? "—"
            return Text(text)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func macAlbumCell(_ entry: WebDAVEntry) -> some View {
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let text = RemoteLibraryDisplayMetadata.albumTitle(for: track) ?? "—"
            return Text(text)
                .foregroundColor(.secondary.opacity(0.85))
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func macDurationCell(_ entry: WebDAVEntry) -> some View {
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let text: String = if let ms = track?.durationMs, ms > 0 {
                MacTimeFormat.format(Double(ms) / 1000)
            } else {
                "--:--"
            }
            return Text(text)
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }

        @ViewBuilder
        private var macEmptyOverlay: some View {
            if displayedEntries.isEmpty, !model.isLoading {
                VStack(spacing: DesignTokens.space12) {
                    Image(systemName: filter.isEmpty ? "folder" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: DesignTokens.font32))
                        .foregroundColor(.secondary)
                    Text(filter.isEmpty ? WebDAVStrings.emptyFolder : WebDAVStrings.filterEmptyTitle)
                        .foregroundColor(.secondary)
                    if !filter.isEmpty {
                        Button("filter_clear".localized) {
                            filter = WebDAVEntryFilter()
                        }
                    }
                }
            }
        }

        // MARK: - 网格（单击选中 / 双击激活）

        private var macGrid: some View {
            ScrollView {
                if displayedEntries.isEmpty, !model.isLoading {
                    macEmptyOverlay
                        .frame(maxWidth: .infinity, minHeight: WebDAVListMetrics.gridEmptyMinHeight)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: WebDAVListMetrics.gridMinWidth), spacing: DesignTokens.space12),
                        ],
                        spacing: DesignTokens.space12
                    ) {
                        ForEach(displayedEntries) { entry in
                            macGridCell(entry)
                        }
                    }
                    .padding(DesignTokens.space12)
                }
            }
        }

        private func macGridCell(_ entry: WebDAVEntry) -> some View {
            let isActive = isActiveEntry(entry)
            let isSelected = selectedEntries.contains(entry.id)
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
                    ? RemoteLibraryDisplayMetadata.title(for: artworkTrack, fallbackName: entry.displayName)
                    : entry.displayName)
                    .font(.callout)
                    .fontWeight(isActive ? .semibold : .regular)
                    .foregroundColor(titleColor(for: entry, isActive: isActive))
                    .lineLimit(2)
                if let state {
                    if state.isDownloading {
                        ProgressView(
                            value: Double(state.downloadedBytes),
                            total: Double(max(state.totalBytes ?? state.downloadedBytes, 1))
                        )
                        .controlSize(.small)
                    } else if let errorKey = state.errorKey {
                        Text(WebDAVStrings.message(for: errorKey))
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
            .gesture(
                TapGesture(count: 2).onEnded {
                    activateEntry(entry)
                }
                .exclusively(before: TapGesture(count: 1).onEnded {
                    selectedEntries = [entry.id]
                })
            )
            .contextMenu {
                macContextMenu(for: [entry.id])
            }
        }

        // MARK: - 交互

        private func activateEntry(_ entry: WebDAVEntry) {
            if entry.isDirectory {
                Task { await model.open(entry) }
            } else if entry.kind == .audio {
                model.play(entry, engine: playerEngine)
            }
        }

        // MARK: - 右键菜单

        @ViewBuilder
        private func macContextMenu(for selectedIDs: Set<String>) -> some View {
            if selectedIDs.count > 1 {
                // 多选菜单本批不做：批量刮削 sheet 只接受「当前目录」整体，不按选中子集
                EmptyView()
            } else if let id = selectedIDs.first,
                      let entry = displayedEntries.first(where: { $0.id == id }),
                      entry.kind == .audio {
                macAudioContextMenu(for: entry)
            }
        }

        @ViewBuilder
        private func macAudioContextMenu(for entry: WebDAVEntry) -> some View {
            let state = model.libraryState(for: entry)
            let actions = WebDAVEntryMenuPolicy.actions(for: state)
            if state == .installed, let track = model.libraryTrack(for: entry) {
                // 已入库：复用本地曲目右键菜单唯一实现；编辑标签改为 WebDAV 刮削、隐藏废纸篓
                MacTrackContextMenuContent(
                    track: track,
                    model: menu,
                    onPlay: { model.play(entry, engine: playerEngine) },
                    onPlayNext: { _ in model.playNext(entry, engine: playerEngine) },
                    onShowArtist: onShowArtist,
                    onShowAlbum: onShowAlbum,
                    onEditTags: { scrapeSelection = WebDAVScrapeSelection(entry: entry) },
                    showsTrash: false
                )
            } else {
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
                if actions.contains(.scrape) {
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
                        .foregroundColor(.secondary)
                }
            }
        }

        // MARK: - 行视觉口径

        private func iconName(for entry: WebDAVEntry) -> String {
            switch entry.kind {
            case .directory: return "folder.fill"
            case .audio: return "music.note"
            case .other: return "doc"
            }
        }

        private func iconColor(for entry: WebDAVEntry) -> Color {
            switch entry.kind {
            case .directory: return appAccentColor
            case .audio: return appAccentColor
            case .other: return .secondary
            }
        }

        private func titleColor(for entry: WebDAVEntry, isActive: Bool) -> Color {
            if isActive { return appAccentColor }
            return entry.kind == .other ? .secondary : .primary
        }
    }

#endif
