//
//  SMBLibraryView+MacList.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 / SMB-3 · macOS 列表 / 网格（2026-12-22）。
//  - Table 原生交互：单击选中、双击播放/进入目录（primaryAction），隐藏表头；
//  - 工具条（定位 / 筛选 / 排序 / 列表·网格）在 SMBLibraryView+MacToolbar.swift；
//  - 当前播放行：标题强调色 + semibold，首列挂 MacTableRowHighlight（复用唯一实现）；
//  - 网格：LazyVGrid 单击选中 / 双击激活；当前播放高亮 / 进度 / 错误可见；
//  - 右键菜单：音频行「播放 / 下一首播放」、目录行「打开」，判据唯一入口 SMBEntryMenuPolicy；
//  - 背景与本地列表同一条 .macGlassListBackground() + MacGlassTableBackdropStripper() 链。
//
//  TingFiMac 专属；iOS 分支不编译（文件整体 #if os(macOS)）。
//

#if os(macOS)
    import SwiftUI

    extension SMBLibraryView {
        // MARK: - 页面骨架

        var macBody: some View {
            VStack(spacing: DesignTokens.space0) {
                VStack(alignment: .leading, spacing: DesignTokens.space8) {
                    breadcrumb
                    librarySection
                    if let error = model.error {
                        errorBanner(error)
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
                Text(SMBStrings.filterNameTitle)
                    .font(.headline)
                TextField(
                    "",
                    text: $filterNameDraft,
                    prompt: Text(SMBStrings.filterNamePlaceholder)
                )
                .macSettingsGlassField()
                .accessibilityLabel(SMBStrings.filterNameTitle)
                .onSubmit { applyFilterName() }
                HStack(spacing: DesignTokens.space8) {
                    Button(SMBStrings.filterClear) {
                        filterNameDraft = ""
                        filter.nameContains = ""
                        showFilterNamePrompt = false
                    }
                    Spacer()
                    Button(SMBStrings.cancel) {
                        showFilterNamePrompt = false
                    }
                    Button(SMBStrings.filterApply) {
                        applyFilterName()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(DesignTokens.space16)
            .frame(minWidth: SMBListMetrics.filterSheetMinWidth)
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
            .tableColumnHeaders(.hidden)
            .contextMenu(forSelectionType: String.self) { selectedIDs in
                macContextMenu(for: selectedIDs)
            } primaryAction: { selectedIDs in
                guard let id = selectedIDs.first,
                      let entry = displayedEntries.first(where: { $0.id == id })
                else { return }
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
        private func macArtworkCell(_ entry: SMBEntry) -> some View {
            if entry.kind == .audio, let track = displayTrack(for: entry) {
                MacArtworkThumbnail(
                    track: track,
                    size: SMBListMetrics.artworkSize,
                    cornerRadius: SMBListMetrics.artworkCornerRadius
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
                    .frame(width: SMBListMetrics.artworkSize, height: SMBListMetrics.artworkSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }

        private func macNameCell(_ entry: SMBEntry) -> some View {
            let isActive = isActiveEntry(entry)
            let state = model.rowState(for: entry)
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let title = entry.kind == .audio
                ? RemoteLibraryDisplayMetadata.title(for: track, fallbackName: entry.name)
                : entry.name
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
                        downloadProgressRow(state: state)
                    } else if let message = state.errorMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func macArtistCell(_ entry: SMBEntry) -> some View {
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let text = RemoteLibraryDisplayMetadata.artistName(for: track) ?? "—"
            return Text(text)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func macAlbumCell(_ entry: SMBEntry) -> some View {
            let track: Track? = entry.kind == .audio ? displayTrack(for: entry) : nil
            let text = RemoteLibraryDisplayMetadata.albumTitle(for: track) ?? "—"
            return Text(text)
                .foregroundColor(.secondary.opacity(0.85))
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func macDurationCell(_ entry: SMBEntry) -> some View {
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
                    Text(filter.isEmpty ? SMBStrings.emptyFolder : SMBStrings.filterEmptyTitle)
                        .foregroundColor(.secondary)
                    if !filter.isEmpty {
                        Button(SMBStrings.filterClear) {
                            filter = RemoteEntryFilter()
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
                        .frame(maxWidth: .infinity, minHeight: SMBListMetrics.gridEmptyMinHeight)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: SMBListMetrics.gridMinWidth), spacing: DesignTokens.space12),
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

        @ViewBuilder
        private func macGridCell(_ entry: SMBEntry) -> some View {
            let cell = smbGridCellContent(entry, isSelected: selectedEntries.contains(entry.id))
                .gesture(
                    TapGesture(count: 2).onEnded {
                        activateEntry(entry)
                    }
                    .exclusively(before: TapGesture(count: 1).onEnded {
                        selectedEntries = [entry.id]
                    })
                )
            if SMBEntryMenuPolicy.actions(for: entry).isEmpty {
                cell
            } else {
                cell.contextMenu {
                    smbMenu(for: entry)
                }
            }
        }

        // MARK: - 右键菜单

        @ViewBuilder
        private func macContextMenu(for selectedIDs: Set<String>) -> some View {
            if selectedIDs.count == 1,
               let id = selectedIDs.first,
               let entry = displayedEntries.first(where: { $0.id == id }),
               !SMBEntryMenuPolicy.actions(for: entry).isEmpty {
                smbMenu(for: entry)
            }
        }
    }

#endif
