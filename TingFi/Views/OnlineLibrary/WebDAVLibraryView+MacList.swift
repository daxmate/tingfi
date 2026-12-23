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
            RemoteLibraryTable(
                rows: displayedRows,
                selection: $selectedEntries,
                activeID: activeEntryID,
                accentColor: appAccentColor,
                locateRequestID: locateRequestID,
                locateRow: locateRow,
                onCancelDownload: { model.cancelPlayback() },
                primaryAction: { id in
                    guard let entry = displayedEntries.first(where: { $0.id == id }) else { return }
                    activateEntry(entry)
                },
                contextMenu: { ids in macContextMenu(for: ids) }
            )
            .overlay { macEmptyOverlay }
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

        // MARK: - 网格（共享 RemoteLibraryGridCell；单击选中 / 双击激活）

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

        @ViewBuilder
        private func macGridCell(_ entry: WebDAVEntry) -> some View {
            let row = model.remoteRow(for: entry, cacheRoot: cacheRoot)
            let cell = RemoteLibraryGridCell(
                row: row,
                isActive: isActiveEntry(entry),
                isSelected: selectedEntries.contains(entry.id),
                accentColor: appAccentColor,
                onCancelDownload: { model.cancelPlayback() }
            )
            .gesture(
                TapGesture(count: 2).onEnded {
                    activateEntry(entry)
                }
                .exclusively(before: TapGesture(count: 1).onEnded {
                    selectedEntries = [entry.id]
                })
            )
            if row.hasMenu {
                cell.contextMenu {
                    macContextMenu(for: [entry.id])
                }
            } else {
                cell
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

        // MARK: - 右键菜单（共享 RemoteLibraryContextMenuContent）

        @ViewBuilder
        private func macContextMenu(for selectedIDs: Set<String>) -> some View {
            if selectedIDs.count == 1,
               let id = selectedIDs.first,
               let entry = displayedEntries.first(where: { $0.id == id }) {
                let row = model.remoteRow(for: entry, cacheRoot: cacheRoot)
                if row.hasMenu {
                    RemoteLibraryContextMenuContent(
                        row: row,
                        menu: menu,
                        onShowArtist: onShowArtist,
                        onShowAlbum: onShowAlbum,
                        onPlay: { model.play(entry, engine: playerEngine) },
                        onPlayNext: { model.playNext(entry, engine: playerEngine) },
                        onOpen: { Task { await model.open(entry) } },
                        onScrape: { scrapeSelection = WebDAVScrapeSelection(entry: entry) },
                        onEditTags: { scrapeSelection = WebDAVScrapeSelection(entry: entry) }
                    )
                }
            }
        }
    }

#endif
