//
//  SMBLibraryView+MacList.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 / SMB-3 · macOS 列表 / 网格（2026-12-22）。
//  - Table 原生交互：单击选中、双击播放/进入目录（primaryAction），隐藏表头；
//  - 工具条（定位 / 筛选 / 排序 / 列表·网格）在 SMBLibraryView+MacToolbar.swift；
//  - 当前播放行：标题强调色 + semibold，首列挂 MacTableRowHighlight（复用唯一实现）；
//  - 网格：LazyVGrid 单击选中 / 双击激活；当前播放高亮 / 进度 / 错误可见；
//  - 右键菜单：共享 RemoteLibraryContextMenuContent（判据唯一入口 RemoteLibraryEntryMenuPolicy）；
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

        // MARK: - Table（共享 RemoteLibraryTable；单击选中 / 双击播放）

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

        // MARK: - 网格（共享 RemoteLibraryGridCell；单击选中 / 双击激活）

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
            let row = model.remoteRow(for: entry)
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

        // MARK: - 右键菜单（共享 RemoteLibraryContextMenuContent）

        @ViewBuilder
        private func macContextMenu(for selectedIDs: Set<String>) -> some View {
            if selectedIDs.count == 1,
               let id = selectedIDs.first,
               let entry = displayedEntries.first(where: { $0.id == id }) {
                let row = model.remoteRow(for: entry)
                if row.hasMenu {
                    RemoteLibraryContextMenuContent(
                        row: row,
                        menu: menu,
                        onShowArtist: onShowArtist,
                        onShowAlbum: onShowAlbum,
                        onPlay: { model.play(entry, engine: playerEngine) },
                        onPlayNext: { model.playNext(entry, engine: playerEngine) },
                        onOpen: { Task { await model.open(entry) } },
                        onScrape: nil,
                        onEditTags: nil
                    )
                }
            }
        }
    }

#endif
