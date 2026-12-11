//
//  LyricsSearchView.swift
//  TingFi
//
//  歌词搜索页：小歌词窗口右滑从左侧滑入。
//  双源搜索（网易云 + lrclib）候选列表，用户手动挑选；选中后持久化为该歌曲的手动指定歌词。
//  背景与全屏歌词页一致（不透明系统底色 + 媒体库同款光晕），交互参考桌面版 LyricSpecModal。
//

import SwiftUI

struct LyricsSearchView: View {
    let track: Track
    /// App 强调色（读环境值；根注入见 ContentView）
    @Environment(\.appAccentColor) private var accentColor
    /// 2026-09-19 批 4：无状态服务入口（组合根 `AppServices` 注入）
    @Environment(AppServices.self) private var services
    let onClose: () -> Void
    /// 应用搜索结果（选中候选）或恢复自动（nil）；由外层负责刷新歌词显示
    let onApply: (Lyrics?) -> Void
    /// 「自制歌词」入口（页面常驻行）；nil = 不显示（既有调用点保持原样可编译）
    let onCreateLyrics: (() -> Void)?

    @State private var searchTitle: String
    @State private var searchArtist: String
    @State private var searching = false
    @State private var searched = false
    @State private var searchError = ""
    @State private var results: [LyricsSearchCandidate] = []
    @State private var applyingIndex: Int?
    @State private var manualActive = false
    /// 手动歌词来自「自制歌词」（界面标注来源）
    @State private var manualIsGenerated = false
    @State private var dragX: CGFloat = 0
    /// 首次进入歌词搜索页的手势提示气泡
    @State private var showHint = false

    init(
        track: Track,
        onClose: @escaping () -> Void,
        onApply: @escaping (Lyrics?) -> Void,
        onCreateLyrics: (() -> Void)? = nil
    ) {
        self.track = track
        self.onClose = onClose
        self.onApply = onApply
        self.onCreateLyrics = onCreateLyrics
        // 显示值≠查询值：这里是发给网易云/lrclib 的查询串（按 UI 语言转字形会降低命中率），保持原文
        _searchTitle = State(initialValue: track.title)
        // 歌手名预填原本在 init 内同步 DB 读（阻塞初始化），改到 onAppear 的 Task 里
        _searchArtist = State(initialValue: "")
    }

    var body: some View {
        ZStack {
            // 版式全在 LyricsSearchContent（真机与帮助页演示共用）；这里只持有搜索状态与网络动作。
            LyricsSearchContent(
                trackTitle: track.displayTitle,
                searchTitle: $searchTitle,
                searchArtist: $searchArtist,
                searching: searching,
                searched: searched,
                searchError: searchError,
                results: results,
                applyingIndex: applyingIndex,
                manualActive: manualActive,
                manualIsGenerated: manualIsGenerated,
                onClose: onClose,
                onSearch: doSearch,
                onCreateLyrics: onCreateLyrics,
                onApply: { candidate, index in apply(candidate, at: index) },
                onRestoreAuto: restoreAuto
            )
        }
        // 封面毛玻璃底：走「背景修饰器」接法（不能包 ZStack，否则整页被撑宽，见 f21a109）。
        // 原「不透明底色 + 媒体库光晕」整体作为装饰底节点原地保留：玻璃生效时由容器隐藏，
        // 关闭时逐像素回原样（见 ArtworkGlassScreenBackground）。
        .background {
            ArtworkGlassScreenBackground {
                ZStack {
                    // 不透明底色：玻璃关闭时挡住宿主播放页封面（否则文字被下层封面干扰）
                    Color(uiColor: .systemBackground)
                    // 媒体库同款背景光晕（跟随设置主题色变化）
                    ScreenSpecificBackgroundView(screen: .library)
                }
                .ignoresSafeArea()
            }
        }
        .onAppear {
            // 首次进入歌词搜索页：触发手势提示气泡（之后永不再现）
            withAnimation(.easeOut(duration: 0.3)) {
                showHint = HintCoordinator.showIfNeeded(.lyricsSearchPage)
            }
            Task {
                manualActive = await services.lyricsManager.hasManualLyrics(for: track)
                manualIsGenerated = await services.lyricsManager.manualLyrics(for: track)?.isGenerated == true
                // 预填歌手名（原 init 内同步 DB 读挪到这里；先填再搜，首次自动搜索带歌手过滤）
                let artistName: String = {
                    guard let artistId = track.artistId,
                          let artist = try? LibraryReads.artist(id: artistId) else {
                        return ""
                    }
                    return artist.name
                }()
                if !artistName.isEmpty {
                    searchArtist = artistName
                }
                // 进入页面自动搜索当前歌曲（预填关键词），用户可改词再搜
                doSearch()
            }
        }
        // 左滑关闭：跟手位移，达阈值/快速回甩滑出（与全屏歌词页右滑关闭同款，方向镜像）。
        // simultaneousGesture：结果列表是 ScrollView，普通 .gesture 优先级低于子视图，
        // 列表区域左滑会被滚动视图吃掉（只有空白区能滑）；simultaneous 与列表互不取消——
        // 纵向滚动正常、左滑关闭仍可用（与 LyricsView 同款模式）。
        .offset(x: dragX)
        // 首次进入的手势提示气泡：顶部浮层（卡片自身不拦截卡片外区域）
        .overlay(alignment: .top) {
            if showHint {
                HintCardView(
                    title: Localized.hintSearchTitle,
                    lines: [Localized.hintSearchLine1],
                    accentColor: accentColor,
                    onDismiss: {
                        withAnimation(.easeOut(duration: 0.3)) {
                            showHint = false
                        }
                    }
                )
                .padding(.top, DesignTokens.space64)
                .padding(.horizontal, DesignTokens.space20)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard value.translation.width < 0 else { return }
                    dragX = value.translation.width
                }
                .onEnded { value in
                    if PlayerDismissGesture.shouldDismissLyricsSearch(
                        translation: value.translation.width,
                        predictedTranslation: value.predictedEndTranslation.width
                    ) {
                        onClose()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragX = 0
                        }
                    }
                }
        )
    }

    // MARK: - Actions

    /// 恢复自动歌词：清掉手动指定并通知外层重新加载（原来内联在状态行按钮里）。
    private func restoreAuto() {
        Task {
            await services.lyricsManager.clearManualLyrics(for: track)
            manualActive = false
            onApply(nil) // 恢复自动：外层重新加载
        }
    }

    private func doSearch() {
        let title = searchTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else {
            searchError = "lyrics_search_enter_title".localized
            return
        }
        guard !searching else { return }

        searchError = ""
        searched = false
        results = []
        searching = true
        let artist = searchArtist.trimmingCharacters(in: .whitespaces)

        Task {
            let candidates = await services.lyricsSearchProvider.search(title: title, artist: artist)
            await MainActor.run {
                results = candidates
                searched = true
                searching = false
            }
        }
    }

    private func apply(_ candidate: LyricsSearchCandidate, at index: Int) {
        guard applyingIndex == nil else { return }
        applyingIndex = index
        searchError = ""

        Task {
            let lyrics = await services.lyricsManager.apply(candidate: candidate, for: track)
            await MainActor.run {
                applyingIndex = nil
                if let lyrics {
                    manualActive = true
                    manualIsGenerated = false
                    onApply(lyrics)
                } else {
                    searchError = "lyrics_search_apply_failed".localized
                }
            }
        }
    }
}

// MARK: - Preview

#Preview {
    LyricsSearchView(
        track: Track(
            stableId: "preview",
            title: "花海",
            path: "/tmp/preview.flac"
        ),
        onClose: {},
        onApply: { _ in }
    )
    .environment(\.appAccentColor, .red)
}
