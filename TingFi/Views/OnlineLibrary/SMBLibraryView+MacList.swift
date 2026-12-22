//
//  SMBLibraryView+MacList.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 · macOS 列表（2026-12-22）。
//  - Table 原生交互：单击选中、双击播放/进入目录（primaryAction），隐藏表头；
//  - 当前播放行：标题强调色 + semibold，首列挂 MacTableRowHighlight（复用唯一实现）；
//  - 背景与本地列表同一条 .macGlassListBackground() + MacGlassTableBackdropStripper() 链；
//  - 工具条（定位 / 筛选 / 排序 / 视图 / 右键菜单）留到 SMB-3，本批不做。
//
//  TingFiMac 专属；iOS 分支不编译（文件整体 #if os(macOS)）。
//

#if os(macOS)
    import SwiftUI

    extension SMBLibraryView {
        var macBody: some View {
            VStack(spacing: DesignTokens.space0) {
                VStack(alignment: .leading, spacing: DesignTokens.space8) {
                    breadcrumb
                    if let error = model.error {
                        errorBanner(error)
                    }
                }
                .padding(.horizontal, DesignTokens.space12)
                .padding(.vertical, DesignTokens.space8)
                Divider()
                macTable
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: model.entries) { _, newEntries in
                let valid = Set(newEntries.map(\.id))
                selectedEntries.formIntersection(valid)
            }
        }

        private var macTable: some View {
            Table(model.entries, selection: $selectedEntries) {
                TableColumn("") { entry in
                    macNameCell(entry)
                        .background(
                            MacTableRowHighlight(
                                isActive: isActiveEntry(entry),
                                accent: appAccentColor
                            )
                        )
                }
                .width(min: SMBListMetrics.nameMinWidth, ideal: SMBListMetrics.nameIdealWidth, max: .infinity)

                TableColumn("") { entry in
                    macSizeCell(entry)
                }
                .width(
                    min: SMBListMetrics.sizeMinWidth,
                    ideal: SMBListMetrics.sizeIdealWidth,
                    max: SMBListMetrics.sizeMaxWidth
                )

                TableColumn("") { entry in
                    macModifiedCell(entry)
                }
                .width(
                    min: SMBListMetrics.modifiedMinWidth,
                    ideal: SMBListMetrics.modifiedIdealWidth,
                    max: SMBListMetrics.modifiedMaxWidth
                )
            }
            .tableColumnHeaders(.hidden)
            // 右键菜单留到 SMB-3；这里只借 contextMenu 的 primaryAction 挂双击（空菜单不显示）
            .contextMenu(forSelectionType: String.self) { _ in
                EmptyView()
            } primaryAction: { selectedIDs in
                guard let id = selectedIDs.first,
                      let entry = model.entries.first(where: { $0.id == id })
                else { return }
                activateEntry(entry)
            }
            .macGlassListBackground()
            .background(MacGlassTableBackdropStripper())
            .overlay { macEmptyOverlay }
        }

        private func macNameCell(_ entry: SMBEntry) -> some View {
            let isActive = isActiveEntry(entry)
            let state = model.rowState(for: entry)
            return VStack(alignment: .leading, spacing: DesignTokens.space4) {
                HStack(spacing: DesignTokens.space8) {
                    Image(systemName: iconName(for: entry))
                        .foregroundColor(iconColor(for: entry))
                        .font(.system(size: DesignTokens.font20))
                        .frame(width: DesignTokens.space24)
                    Text(entry.name)
                        .fontWeight(isActive ? .semibold : .regular)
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

        @ViewBuilder
        private func macSizeCell(_ entry: SMBEntry) -> some View {
            if let size = entry.size, size > 0 {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

        @ViewBuilder
        private func macModifiedCell(_ entry: SMBEntry) -> some View {
            if let date = entry.modifiedDate {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

        @ViewBuilder
        private var macEmptyOverlay: some View {
            if model.entries.isEmpty, !model.isLoading {
                VStack(spacing: DesignTokens.space12) {
                    Image(systemName: "folder")
                        .font(.system(size: DesignTokens.font32))
                        .foregroundColor(.secondary)
                    Text(SMBStrings.emptyFolder)
                        .foregroundColor(.secondary)
                }
            }
        }

        private func activateEntry(_ entry: SMBEntry) {
            if entry.isDirectory {
                Task { await model.open(entry) }
            } else if WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: entry.isDirectory) {
                model.play(entry, engine: playerEngine)
            }
        }

        private func iconName(for entry: SMBEntry) -> String {
            if entry.isDirectory { return "folder.fill" }
            return WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false) ? "music.note" : "doc"
        }

        private func iconColor(for entry: SMBEntry) -> Color {
            if entry.isDirectory { return .blue }
            return WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false) ? appAccentColor : .secondary
        }

        private func titleColor(for entry: SMBEntry, isActive: Bool) -> Color {
            if isActive { return appAccentColor }
            return WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: false) ? .primary : .secondary
        }
    }

    enum SMBListMetrics {
        static let nameMinWidth: CGFloat = 220
        static let nameIdealWidth: CGFloat = 340
        static let sizeMinWidth: CGFloat = 72
        static let sizeIdealWidth: CGFloat = 88
        static let sizeMaxWidth: CGFloat = 110
        static let modifiedMinWidth: CGFloat = 120
        static let modifiedIdealWidth: CGFloat = 150
        static let modifiedMaxWidth: CGFloat = 190
    }

#endif
