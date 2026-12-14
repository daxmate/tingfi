import SwiftUI

/// 封面下方的小歌词窗口：显示当前句（+翻译），跟随播放进度更新；点击进入全屏歌词。
/// 独立 struct 观察 progress，避免整个 PlayerView 每秒重绘四次。
struct LyricMiniSection: View {
    @Environment(PlayerEngine.self) private var playerEngine
    /// 歌词逐行偏移（默认值在非视图文件；见 LyricLineOffsetStore）。
    @Environment(\.lyricLineOffsetStore) private var lineOffsetStore
    /// 歌词整首偏移（按歌曲存；见 LyricSongOffsetStore）。
    @Environment(\.lyricSongOffsetStore) private var songOffsetStore
    let lyrics: Lyrics?
    let isLoading: Bool

    /// 两层偏移应用后的行（T3：与全屏歌词页同一条时间轴）
    /// 固定顺序：先逐行、再整首。
    private var syncedLines: [LyricsLine] {
        let trackKey = playerEngine.currentTrack?.stableId
        let lineAdjusted = lineOffsetStore.adjustedLines(lyrics?.syncedLyrics ?? [], trackKey: trackKey)
        return songOffsetStore.adjustedLines(lineAdjusted, trackKey: trackKey)
    }

    /// 当前句 index（syncedLyrics 中）；还没到第一句时返回 0
    private var activeIndex: Int? {
        LyricTiming.activeLineIndex(time: playerEngine.progress.playbackTime, in: syncedLines) ?? 0
    }

    private func line(_ index: Int, in lines: [LyricsLine]) -> LyricsLine? {
        guard index >= 0, index < lines.count else { return nil }
        return lines[index]
    }

    /// 无时间轴歌词时的首行（有时间轴歌词时不用）
    private var plainFirstLine: String? {
        guard let lyrics, lyrics.syncedLyrics.isEmpty else { return nil }
        return lyrics.plainLyrics.split(separator: "\n").first.map(String.init)
    }

    /// 版式在 PlayerMiniLyricsContent（真机与帮助页演示共用）；这里只求当前句后换参数。
    var body: some View {
        let lines = syncedLines
        let idx = activeIndex ?? 0
        PlayerMiniLyricsContent(
            previous: line(idx - 1, in: lines)?.displayText,
            current: line(idx, in: lines)?.displayText,
            next: line(idx + 1, in: lines)?.displayText,
            hasSyncedLines: !lines.isEmpty,
            plainFallback: plainFirstLine,
            isLoading: isLoading,
            activeIndex: activeIndex
        )
    }
}

/// Keeps lyric timing updates inside the presented lyrics content instead of
/// invalidating the player and any underlying list.
struct LiveLyricsSheet: View {
    @Environment(PlayerEngine.self) private var playerEngine
    /// 设备延迟（按输出路由存）：只用来把「歌词轴时间」换算回 seek 的音频时间。
    @Environment(LyricOffsetStore.self) private var lyricOffsetStore
    let lyrics: Lyrics?
    let isLoading: Bool
    let onClose: () -> Void
    /// 保存自制歌词后宿主重取歌词（由 PlayerView 传入，页面壳不持有数据源）。
    let onLyricsSaved: () -> Void
    /// 自制歌词页的曲目（Track 的 Identifiable 只在 Mac 侧声明，iOS 用显式 bool 驱动）。
    @State private var draftTrack: Track?
    @State private var showsDraftSheet = false

    var body: some View {
        LyricsView(
            lyrics: lyrics,
            currentTime: playerEngine.progress.playbackTime,
            isLoading: isLoading,
            trackKey: playerEngine.currentTrack?.stableId,
            isPlaying: playerEngine.isPlaying,
            onClose: onClose,
            onCreateLyrics: {
                guard let track = playerEngine.currentTrack else { return }
                draftTrack = track
                showsDraftSheet = true
            },
            // 调整态（T3.1）播放控制：面板 / LyricsView 只给歌词轴时间，
            // seek 时在这里加回设备偏移（LyricsView 的 lyricTime 是全页唯一一次减法）。
            onAdjustPause: { playerEngine.pause() },
            onAdjustResume: { playerEngine.play() },
            onAdjustSeek: { lyricAxisTime in
                let audioTime = lyricAxisTime + lyricOffsetStore.effectiveOffset
                Task { await playerEngine.seek(to: audioTime) }
            },
            onAdjustPlay: { playerEngine.play() },
            onAdjustPausePlayback: { playerEngine.pause() }
        )
        // 自制歌词页挂在本页壳：这里拿得到当前曲目，也继承 AppServices 环境。
        .sheet(isPresented: $showsDraftSheet) {
            if let draftTrack {
                LyricsDraftSheet(track: draftTrack, onSaved: onLyricsSaved, currentLyrics: lyrics)
            }
        }
    }
}

struct MiniPlayerView: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    @Environment(PlayerEngine.self) private var playerEngine
    @Environment(AppServices.self) private var services
    @State private var isExpanded = false
    @State private var currentArtwork: UIImage?
    @State private var settings = DeleteSettings.load()

    var body: some View {
        Group {
            if playerEngine.currentTrack != nil {
                // Mini player that shows sheet when tapped.
                // 版式在 MiniPlayerBarContent（真机与帮助页演示共用）；这里只负责取数与交互。
                MiniPlayerBarContent(
                    title: playerEngine.currentTrack?.displayTitle ?? "",
                    artist: currentArtistName,
                    isPlaying: playerEngine.isPlaying,
                    progressFraction: playbackFraction,
                    artwork: {
                        if let artwork = currentArtwork {
                            Image(uiImage: artwork)
                                .resizable().scaledToFill()
                        } else {
                            Image(systemName: "music.note")
                                .font(.title2)
                                .foregroundColor(.secondary)
                        }
                    },
                    onPrevious: {
                        Task { await playerEngine.previousTrack() }
                    },
                    onPlayPause: {
                        if playerEngine.isPlaying {
                            playerEngine.pause()
                        } else {
                            playerEngine.play()
                        }
                    },
                    onNext: {
                        Task { await playerEngine.nextTrack() }
                    }
                )
                .contentShape(Rectangle())
                // 轻点 = 全屏播放器（原行为）；长按 0.45s = 曲库「所有歌曲」定位当前播放行。
                // 用 ExclusiveGesture 而不是 onTapGesture + onLongPressGesture：后者长按松手时
                // 还会补发一次 tap，会变成「定位 + 全屏」两个动作一起发生。
                .gesture(
                    ExclusiveGesture(
                        LongPressGesture(minimumDuration: 0.45),
                        TapGesture()
                    )
                    .onEnded { value in
                        switch value {
                        case .first: requestLocateCurrentTrack()
                        case .second: isExpanded = true
                        }
                    }
                )
                .fullScreenCover(isPresented: $isExpanded) {
                    // 全屏播放页（2026-08-29：sheet 弹窗改全屏覆盖，无圆角/拖动条/背景露出）
                    PlayerView()
                        .accentColor(accentColor)
                }
                .task(id: playerEngine.currentTrack?.stableId) {
                    if let track = playerEngine.currentTrack {
                        currentArtwork = await services.artworkManager.getArtwork(for: track)
                    } else {
                        currentArtwork = nil
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .navigateToArtistFromPlayer)) { _ in
                    // Minimize the player when artist navigation is requested
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                        isExpanded = false
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .navigateToAlbumFromPlayer)) { _ in
                    // Minimize the player when album navigation is requested
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                        isExpanded = false
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .minimizePlayer)) { _ in
                    // Minimize the player when artwork is tapped
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                        isExpanded = false
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
                    settings = DeleteSettings.load()
                }
            }
        }
        // Handoff（T12）：迷你条可见即代表「正在听」，参与接力发布。
        .handoffSurface(.iosMiniPlayer, isActive: playerEngine.currentTrack != nil)
        .handoffNoticeOverlay()
    }

    /// 长按 mini 播放条 → 请求曲库定位当前播放行（没在播 = 什么都不做）。
    private func requestLocateCurrentTrack() {
        guard playerEngine.currentTrack != nil else { return }
        NotificationCenter.default.post(name: .locateCurrentTrack, object: nil)
    }

    /// 当前曲目的艺人名：没有 artistId 或查不到就整行不显示（与拆分前一致）
    private var currentArtistName: String? {
        guard let artistId = playerEngine.currentTrack?.artistId,
              let artist = try? LibraryReads.artist(id: artistId) else { return nil }
        return ArtistNameNormalizer.displayName(artist.name)
    }

    /// 0…1 已播放比例（薄包装：原 MiniPlayerProgressBar 的 fraction 计算原样搬来，
    /// 非有限值兜底 0；渲染叶在 MiniPlayerProgressFill）。
    private var playbackFraction: Double {
        guard playerEngine.duration > 0 else { return 0 }
        let value = playerEngine.progress.playbackTime / playerEngine.duration
        return max(0, min(1, value.isFinite ? value : 0))
    }
}
