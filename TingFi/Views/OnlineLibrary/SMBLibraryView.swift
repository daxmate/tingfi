//
//  SMBLibraryView.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-2 · 浏览页（双端最小闭环，2026-12-22）。
//
//  - 面包屑 + 上行 + 刷新 + 当前路径；目录点按/双击进入；音频点按/双击下载缓存并播放。
//  - 行内显示下载进度 / 取消 / 错误；当前播放行强调色（stableId == 播放中 Track.stableId）。
//  - iOS 走 List（沿用 SMB 设置页毛玻璃背景）；macOS 列表体验在 SMBLibraryView+MacList.swift
//    （Table 单击选中 / 双击 primaryAction，不引入工具条——SMB-3 再对齐）。
//  - 队列只含当前曲（见 SMBBrowserModel.play）；不另写播放实现，只调 PlayerEngine。
//

import SwiftUI

struct SMBLibraryView: View {
    @Environment(PlayerEngine.self) var playerEngine
    @Environment(\.appAccentColor) var appAccentColor
    @State var model: SMBBrowserModel
    @State var selectedEntries = Set<String>()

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

    // MARK: - iOS 列表

    #if os(iOS)
        private var iOSBody: some View {
            List {
                Section {
                    breadcrumb
                    if let error = model.error {
                        errorBanner(error)
                    }
                }
                .glassClearRowBackground()

                Section {
                    if model.entries.isEmpty, !model.isLoading {
                        Text(SMBStrings.emptyFolder)
                            .foregroundColor(.secondary)
                            .font(.callout)
                    }
                    ForEach(model.entries) { entry in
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
            .overlay {
                if model.isLoading, model.entries.isEmpty {
                    ProgressView()
                }
            }
        }

        @ViewBuilder
        private func row(for entry: SMBEntry) -> some View {
            if entry.isDirectory {
                Button {
                    Task { await model.open(entry) }
                } label: {
                    folderRow(entry: entry)
                }
                .buttonStyle(.plain)
            } else if WebDAVPath.isPlayableAudio(name: entry.name, isDirectory: entry.isDirectory) {
                Button {
                    model.play(entry, engine: playerEngine)
                } label: {
                    audioRow(entry: entry, state: model.rowState(for: entry))
                }
                .buttonStyle(.plain)
            } else {
                otherFileRow(entry: entry)
            }
        }
    #endif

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

    func folderRow(entry: SMBEntry) -> some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: "folder.fill")
                .foregroundColor(.blue)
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
        return VStack(alignment: .leading, spacing: DesignTokens.space4) {
            HStack(spacing: DesignTokens.space12) {
                Image(systemName: "music.note")
                    .foregroundColor(appAccentColor)
                    .font(.system(size: DesignTokens.font20))
                    .frame(width: DesignTokens.space24)
                Text(entry.name)
                    .fontWeight(isActive ? .semibold : .regular)
                    .foregroundColor(isActive ? appAccentColor : .primary)
                    .lineLimit(1)
                Spacer()
                if let size = entry.size, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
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
}
