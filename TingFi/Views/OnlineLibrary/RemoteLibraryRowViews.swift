//
//  RemoteLibraryRowViews.swift
//  TingFi
//
//  网络曲库浏览页共享行/列/网格 UI（2026-12-23，补充 3）：
//  - macOS：RemoteLibraryTable（列集合/顺序/宽度/格式唯一实现，与本地曲库一致）；
//  - iOS：RemoteLibraryListRow（音频 / 目录 / 其它文件三种形状统一）；
//  - 两端网格：RemoteLibraryGridCell。
//  共享层不出现协议分支：输入只来自统一行模型 RemoteLibraryRowModel。
//

import SwiftUI

// MARK: - 网格单元格（两端共用）

struct RemoteLibraryGridCell: View {
    let row: RemoteLibraryRowModel
    let isActive: Bool
    let isSelected: Bool
    let accentColor: Color
    let onCancelDownload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            ZStack(alignment: .bottomLeading) {
                if row.kind == .audio, let track = row.track {
                    RemoteLibraryArtworkFill(track: track, cornerRadius: DesignTokens.radius8)
                } else {
                    RoundedRectangle(cornerRadius: DesignTokens.radius8, style: .continuous)
                        .fill(Color.secondary.opacity(0.12))
                    Image(systemName: iconName)
                        .font(.system(size: DesignTokens.font32))
                        .foregroundColor(iconColor)
                }
                if isActive {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption2)
                        .foregroundColor(accentColor)
                        .padding(DesignTokens.space6)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            Text(row.title)
                .font(.callout)
                .fontWeight(isActive ? .semibold : .regular)
                .foregroundColor(titleColor)
                .lineLimit(2)
            if let download = row.download {
                if download.isDownloading {
                    HStack(spacing: DesignTokens.space6) {
                        ProgressView(
                            value: Double(download.downloadedBytes),
                            total: Double(max(download.totalBytes ?? download.downloadedBytes, 1))
                        )
                        .controlSize(.small)
                        Button(SMBStrings.cancelDownload) {
                            onCancelDownload()
                        }
                        .buttonStyle(.plain)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    }
                } else if let errorText = download.errorText {
                    Text(errorText)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(1)
                }
            }
        }
        .padding(DesignTokens.space8)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius10, style: .continuous)
                .fill(isSelected ? accentColor.opacity(0.14) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius10, style: .continuous)
                .stroke(isSelected ? accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private var iconName: String {
        switch row.kind {
        case .directory: return "folder.fill"
        case .audio: return "music.note"
        case .other: return "doc"
        }
    }

    private var iconColor: Color {
        switch row.kind {
        case .directory, .audio: return accentColor
        case .other: return .secondary
        }
    }

    private var titleColor: Color {
        if isActive { return accentColor }
        return row.kind == .other ? .secondary : .primary
    }
}

// MARK: - iOS 列表行（三种形状统一）

#if os(iOS)
    struct RemoteLibraryListRow: View {
        let row: RemoteLibraryRowModel
        let isActive: Bool
        let accentColor: Color
        let onCancelDownload: () -> Void

        var body: some View {
            switch row.kind {
            case .directory:
                folderRow
            case .other:
                otherFileRow
            case .audio:
                audioRow
            }
        }

        private var folderRow: some View {
            HStack(spacing: DesignTokens.space12) {
                Image(systemName: "folder.fill")
                    .foregroundColor(accentColor)
                    .font(.system(size: DesignTokens.font20))
                    .frame(width: DesignTokens.space24)
                Text(row.title)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }

        private var otherFileRow: some View {
            HStack(spacing: DesignTokens.space12) {
                Image(systemName: "doc")
                    .foregroundColor(.secondary)
                    .font(.system(size: DesignTokens.font20))
                    .frame(width: DesignTokens.space24)
                Text(row.title)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
            }
        }

        private var audioRow: some View {
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                HStack(spacing: DesignTokens.space12) {
                    if let track = row.track {
                        RemoteLibraryArtworkView(
                            track: track,
                            size: RemoteLibraryArtworkMetrics.listRowSize,
                            cornerRadius: DesignTokens.radius8
                        )
                    }
                    VStack(alignment: .leading, spacing: DesignTokens.space4) {
                        Text(row.title)
                            .fontWeight(isActive ? .semibold : .regular)
                            .foregroundColor(isActive ? accentColor : .primary)
                            .lineLimit(1)
                        if let artist = row.artistName {
                            Text(artist)
                                .font(.subheadline)
                                .foregroundColor(isActive ? accentColor.opacity(0.8) : .secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }
                if let download = row.download {
                    if download.isDownloading {
                        HStack(spacing: DesignTokens.space8) {
                            ProgressView(
                                value: Double(download.downloadedBytes),
                                total: Double(max(download.totalBytes ?? download.downloadedBytes, 1))
                            )
                            .controlSize(.small)
                            Button(SMBStrings.cancelDownload) {
                                onCancelDownload()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                        .padding(.leading, DesignTokens.space32)
                    } else if let errorText = download.errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(.leading, DesignTokens.space32)
                    }
                }
            }
            .contentShape(Rectangle())
        }
    }
#endif

// MARK: - macOS 共享表格

#if os(macOS)
    struct RemoteLibraryTable<ContextMenuContent: View>: View {
        let rows: [RemoteLibraryRowModel]
        @Binding var selection: Set<String>
        let activeID: String?
        let accentColor: Color
        let locateRequestID: Int
        let locateRow: Int?
        let onCancelDownload: () -> Void
        let primaryAction: (String) -> Void
        @ViewBuilder let contextMenu: (Set<String>) -> ContextMenuContent
        @State private var columnWidths = MacTrackColumnWidthStore().load()

        var body: some View {
            Table(rows, selection: $selection) {
                TableColumn("") { row in
                    artworkCell(row)
                        .background(
                            MacTableRowHighlight(
                                isActive: row.id == activeID,
                                accent: accentColor
                            )
                        )
                }
                .width(MacTrackColumnLayout.artworkColumnWidth)

                TableColumn("") { row in
                    titleCell(row)
                }
                .width(min: MacTrackColumnLayout.titleMinWidth, ideal: columnWidths.title, max: .infinity)

                TableColumn("") { row in
                    textCell(row.artistName ?? "—", dimmed: false)
                }
                .width(min: MacTrackColumnLayout.artistMinWidth, ideal: columnWidths.artist, max: .infinity)

                TableColumn("") { row in
                    textCell(row.albumTitle ?? "—", dimmed: true)
                }
                .width(min: MacTrackColumnLayout.albumMinWidth, ideal: columnWidths.album, max: .infinity)

                TableColumn("") { row in
                    durationCell(row)
                }
                .width(MacTrackColumnLayout.durationColumnWidth)
            }
            .tableColumnHeaders(.hidden)
            // 与本地曲库共用唯一拖拽/持久化入口；网络曲库无 ♥ 列 = 5 列（0 封面/1 标题/2 艺人/3 专辑/4 时长）
            .macTrackColumnWidthDrag(widths: $columnWidths, minimumColumnCount: 5)
            .contextMenu(forSelectionType: String.self) { selectedIDs in
                contextMenu(selectedIDs)
            } primaryAction: { selectedIDs in
                guard let id = selectedIDs.first else { return }
                primaryAction(id)
            }
            .background(
                MacTableLocateScroller(request: locateRequestID, row: locateRow)
                    .allowsHitTesting(false)
            )
            // 覆盖式侧栏（全屏等）下按侧栏右缘裁剪绘制：与本地曲目列表共用唯一裁剪入口
            // `MacTableHorizontalBehavior.applySidebarClip`，几何观察由观察者持续重算。
            .background(MacTableSidebarClipObserver().allowsHitTesting(false))
            .macGlassListBackground()
            .background(MacGlassTableBackdropStripper())
            .onChange(of: locateRequestID) { _, _ in
                if let activeID {
                    selection = [activeID]
                }
            }
        }

        @ViewBuilder
        private func artworkCell(_ row: RemoteLibraryRowModel) -> some View {
            if row.kind == .audio, let track = row.track {
                MacArtworkThumbnail(
                    track: track,
                    size: RemoteLibraryTableMetrics.artworkSize,
                    cornerRadius: RemoteLibraryTableMetrics.artworkCornerRadius
                )
                .overlay(alignment: .bottomLeading) {
                    if row.id == activeID {
                        MacPlayingBadge(size: 12)
                            .padding(DesignTokens.space2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                Image(systemName: row.kind == .directory ? "folder.fill" : "doc")
                    .foregroundColor(row.kind == .directory ? accentColor : .secondary)
                    .font(.system(size: DesignTokens.font20))
                    .frame(width: RemoteLibraryTableMetrics.artworkSize, height: RemoteLibraryTableMetrics.artworkSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }

        private func titleCell(_ row: RemoteLibraryRowModel) -> some View {
            let isActive = row.id == activeID
            return VStack(alignment: .leading, spacing: DesignTokens.space4) {
                HStack(spacing: DesignTokens.space4) {
                    if row.kind == .audio, let track = row.track {
                        NetworkSourceBadge(track: track)
                    }
                    Text(row.title)
                        .fontWeight(isActive ? .semibold : .medium)
                        .foregroundColor(titleColor(row, isActive: isActive))
                        .lineLimit(1)
                    if row.kind == .directory {
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                if let download = row.download {
                    if download.isDownloading {
                        HStack(spacing: DesignTokens.space8) {
                            ProgressView(
                                value: Double(download.downloadedBytes),
                                total: Double(max(download.totalBytes ?? download.downloadedBytes, 1))
                            )
                            .controlSize(.small)
                            Button(SMBStrings.cancelDownload) {
                                onCancelDownload()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                    } else if let errorText = download.errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func textCell(_ text: String, dimmed: Bool) -> some View {
            Text(text)
                .foregroundColor(dimmed ? .secondary.opacity(0.85) : .secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }

        private func durationCell(_ row: RemoteLibraryRowModel) -> some View {
            let text: String = if let ms = row.durationMs, ms > 0 {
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

        private func titleColor(_ row: RemoteLibraryRowModel, isActive: Bool) -> Color {
            if isActive { return accentColor }
            return row.kind == .other ? .secondary : .primary
        }
    }

    enum RemoteLibraryTableMetrics {
        static let artworkSize: CGFloat = 28
        static let artworkCornerRadius: CGFloat = DesignTokens.radius4
    }
#endif
