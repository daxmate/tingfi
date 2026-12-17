//
//  MacPlaylistWindowView.swift
//  TingFi
//
//  macOS 歌单独立窗口（T9）内容与唯一打开入口。
//
//  为什么不复用 MacTrackListView：那张表是「排序 + 筛选 + 视图模式」的全库列表，
//  显示顺序由 sortOrder 决定；歌单窗口的顺序**就是歌单自身 order**（拖拽即写回），
//  用 Table 的排序列会与存储语义打架。这里复用行内素材（MacArtworkThumbnail）、
//  只读入口（LibraryReads）、歌单写入口（AppCoordinator）与格式化纯函数，
//  行交互按 macOS 队列面板既有做法（List + onMove）。
//
//  多窗口同步：写入全部经 AppCoordinator 既有入口 → 唯一 post 点广播 .playlistsChanged
//  → 每个窗口（含自己）在订阅里重读库。写入路径不刷新、刷新路径不写入，无回环。
//

import SwiftUI

/// 打开歌单窗口的唯一入口（全仓唯一 openWindow(id:) 调用点，契约测试守）。
/// OpenWindowAction 是主 actor 隔离的：打开动作只在视图事件里调用。
@MainActor
struct MacPlaylistWindowOpener {
    let action: OpenWindowAction

    func open(slug: String) {
        action(id: MacPlaylistWindowRules.windowID, value: slug)
    }
}

/// 歌单独立窗口场景根：独立场景环境装配 + 整窗玻璃统一入口（与主窗 / 设置窗同配方）。
/// 放在本文件而非组合根：TingFiMacApp.swift 已贴近 600 行结构预算。
struct MacPlaylistWindowScene: View {
    let slug: String?
    let locale: Locale

    var body: some View {
        AccentInjector {
            Group {
                if let slug {
                    MacPlaylistWindowView(slug: slug)
                } else {
                    Color.clear
                }
            }
            // 独立场景不继承主窗环境 → 本窗口消费的 App 级对象（含玻璃场景 / 封面）在此显式装配
            .macGlassWindowScene()
            .environment(\.locale, locale)
            .environment(AppCoordinator.shared)
            .environment(PlayerEngine.shared)
            .environment(AppServices.live)
        }
    }
}

struct MacPlaylistWindowView: View {
    @Environment(\.appAccentColor) private var appAccentColor
    @Environment(AppCoordinator.self) private var appCoordinator
    @Environment(PlayerEngine.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var model: MacPlaylistWindowModel
    @State private var selection = Set<String>()

    init(slug: String) {
        _model = State(initialValue: MacPlaylistWindowModel(slug: slug))
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 560, minHeight: 360)
        .navigationTitle(model.title.isEmpty ? "playlist_window_title".localized : model.title)
        .onAppear { model.load(showingSpinner: true) }
        // 唯一 post 点（AppCoordinator 写入口）→ 所有歌单窗口 + 主窗统一重读。
        .onReceive(NotificationCenter.default.publisher(for: .playlistsChanged)) { note in
            guard MacPlaylistWindowRules.shouldReload(
                windowPlaylistId: model.playlistId,
                notificationObject: note.object
            ) else { return }
            model.load()
        }
        // 曲目标签/封面被重刮后，行内事实来自 DB，需重拉（与主窗歌单详情同口径）
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            model.load()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(model.title.isEmpty ? "playlist_window_title".localized : model.title)
                    .font(.title3)
                    .fontWeight(.bold)
                    .lineLimit(1)
                Text(String(format: "track_count".localized, model.entries.count))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            MacActionButton(
                title: "playlist_manage_play_all".localized,
                systemImage: "play.fill"
            ) { playAll() }
                .disabled(model.entries.isEmpty)
            MacActionButton(
                title: "close".localized,
                systemImage: "xmark"
            ) { dismiss() }
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space10)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .missing:
            missingView
        case .ready:
            readyContent
        }
    }

    /// 歌单被删 / slug 找不到：空态 + 关闭提示（窗口不崩、不留死链）。
    private var missingView: some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: "questionmark.folder")
                .font(.system(size: DesignTokens.font40))
                .foregroundColor(.secondary)
            Text("playlist_window_missing_title".localized)
                .font(.title3)
            Text("playlist_window_missing_hint".localized)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("close".localized) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(DesignTokens.space24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var readyContent: some View {
        if model.entries.isEmpty {
            MacSmartPlaylistEmptyView(message: "playlist_manage_empty".localized, retry: nil)
        } else {
            VStack(spacing: DesignTokens.space0) {
                if !selection.isEmpty {
                    selectionBar
                    Divider()
                }
                trackList
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: DesignTokens.space8) {
            Text(String(format: "selected_count_plural".localized, selection.count))
                .font(.caption)
                .foregroundColor(.secondary)
            Button(role: .destructive) {
                model.removeEntries(ids: selection, using: appCoordinator)
                selection = []
            } label: {
                Label("playlist_manage_remove_from_playlist".localized, systemImage: "minus.circle")
            }
            Menu {
                ForEach(model.targets, id: \.slug) { target in
                    Button(target.title) {
                        model.moveEntries(ids: selection, to: target, using: appCoordinator)
                        selection = []
                    }
                }
            } label: {
                Label("playlist_move_to_playlist".localized, systemImage: "arrow.right.circle")
            }
            .disabled(model.targets.isEmpty)
            Spacer()
        }
        .padding(.horizontal, DesignTokens.space12)
        .padding(.vertical, DesignTokens.space6)
    }

    private var trackList: some View {
        List(selection: $selection) {
            ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                row(entry, at: index)
                    .tag(entry.id)
            }
            .onMove { offsets, destination in
                model.moveEntries(
                    fromOffsets: offsets,
                    toOffset: destination,
                    using: appCoordinator
                )
                selection = []
            }
            .moveDisabled(!model.isReorderable)
        }
        .listStyle(.inset)
        // 整窗玻璃生效时 List 让路（读 macWindowGlassActive / macSettingsGlassActive 并集）
        .macSheetGlassListBackground()
        // 单击选中（List 原生）、双击播放（primaryAction）；右键菜单只提供本窗口相关动作，
        // 不复用曲库整份菜单（那份契约只允许三个既有宿主）。
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first, let entry = entry(id: id) {
                Button("play".localized) { play(entry) }
                Divider()
                Button("playlist_manage_remove_from_playlist".localized, role: .destructive) {
                    model.removeEntries(ids: ids, using: appCoordinator)
                    selection = []
                }
            } else if ids.count > 1 {
                Button("playlist_manage_remove_from_playlist".localized, role: .destructive) {
                    model.removeEntries(ids: ids, using: appCoordinator)
                    selection = []
                }
                if !model.targets.isEmpty {
                    Menu("playlist_move_to_playlist".localized) {
                        ForEach(model.targets, id: \.slug) { target in
                            Button(target.title) {
                                model.moveEntries(ids: ids, to: target, using: appCoordinator)
                            }
                        }
                    }
                }
            }
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first, let entry = entry(id: id) else { return }
            play(entry)
        }
    }

    private func row(_ entry: MacPlaylistWindowEntry, at index: Int) -> some View {
        let isActive = entry.track.stableId == player.currentTrack?.stableId
        return HStack(spacing: DesignTokens.space10) {
            Text("\(index + 1)")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .frame(width: 24, alignment: .trailing)

            Image(systemName: isActive ? "speaker.wave.2.fill" : "line.3.horizontal")
                .font(.caption)
                .foregroundColor(isActive ? appAccentColor : .secondary)
                .frame(width: 14)

            MacArtworkThumbnail(
                track: entry.track,
                size: 34,
                cornerRadius: DesignTokens.radius4,
                placeholderIcon: "music.note"
            )

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(entry.track.displayTitle)
                    .fontWeight(isActive ? .semibold : .regular)
                    .foregroundColor(isActive ? appAccentColor : .primary)
                    .lineLimit(1)
                if let artist = entry.artistName, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: DesignTokens.space8)
            if let duration = MacTrackDetailModel.formatDuration(ms: entry.track.durationMs) {
                Text(duration)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, DesignTokens.space2)
        .contentShape(Rectangle())
    }

    // MARK: - Actions

    private func entry(id: String) -> MacPlaylistWindowEntry? {
        model.entries.first { $0.id == id }
    }

    private func playAll() {
        guard let first = model.entries.first else { return }
        play(first)
    }

    /// 双击播放：队列 = 该歌单当前顺序（与主窗歌单详情「队列=歌单曲目」语义一致）。
    private func play(_ entry: MacPlaylistWindowEntry) {
        let queue = model.entries.map(\.track)
        Task {
            await player.playTrack(entry.track, queue: queue)
        }
    }
}
