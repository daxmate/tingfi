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
//

import SwiftUI

struct WebDAVLibraryView: View {
    @Environment(PlayerEngine.self) private var playerEngine
    @State private var model: WebDAVBrowserModel
    @State private var scrapeSelection: WebDAVScrapeSelection?
    @State private var batchRequest: WebDAVScrapeBatchRequest?

    init(
        server: WebDAVServer,
        settings: WebDAVSettings,
        cache: WebDAVCacheStore
    ) {
        _model = State(
            initialValue: WebDAVBrowserModel(
                server: server,
                settings: settings,
                cache: cache
            )
        )
    }

    var body: some View {
        List {
            Section {
                breadcrumb
                librarySection
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif

            if let errorKey = model.errorKey {
                Section {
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
                #if os(iOS)
                .glassClearRowBackground()
                #endif
            }

            Section {
                if model.entries.isEmpty, !model.isLoading {
                    Text(WebDAVStrings.emptyFolder)
                        .foregroundColor(.secondary)
                        .font(.callout)
                }
                ForEach(model.entries) { entry in
                    row(for: entry)
                }
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif
        }
        .webDAVListStyle()
        .macSheetGlassListBackground()
        #if os(iOS)
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
        #endif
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
            .frame(minWidth: 560, minHeight: 420)
        #endif
    }

    // MARK: - 面包屑

    private var breadcrumb: some View {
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
    private var librarySection: some View {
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

    // MARK: - 行

    @ViewBuilder
    private func row(for entry: WebDAVEntry) -> some View {
        let state = model.rowState(for: entry)
        if entry.isDirectory {
            Button {
                Task { await model.open(entry) }
            } label: {
                HStack(spacing: DesignTokens.space12) {
                    Image(systemName: "folder.fill")
                        .foregroundColor(.blue)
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
            .buttonStyle(.plain)
        } else if WebDAVPath.isPlayableAudio(name: entry.displayName, isDirectory: false) {
            Button {
                model.play(entry, engine: playerEngine)
            } label: {
                audioRow(entry: entry, state: state)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    scrapeSelection = WebDAVScrapeSelection(entry: entry)
                } label: {
                    Label(WebDAVStrings.scrapeMenu, systemImage: "sparkles")
                }
            }
        } else {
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
    }

    private func audioRow(entry: WebDAVEntry, state: WebDAVBrowserModel.RowState?) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            HStack(spacing: DesignTokens.space12) {
                Image(systemName: "music.note")
                    .foregroundColor(.accentColor)
                    .font(.system(size: DesignTokens.font20))
                    .frame(width: DesignTokens.space24)
                Text(entry.displayName)
                    .lineLimit(1)
                Spacer()
                if let size = entry.contentLength, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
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

private extension View {
    @ViewBuilder
    func webDAVListStyle() -> some View {
        #if os(iOS)
            self.listStyle(.insetGrouped)
        #else
            self
        #endif
    }
}
