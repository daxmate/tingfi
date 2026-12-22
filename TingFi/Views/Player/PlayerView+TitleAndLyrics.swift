//
//  PlayerView+TitleAndLyrics.swift
//  TingFi
//
//  播放页**标题 / 歌手 / 歌词区**：标题与歌手按钮（跳专辑 / 艺术家）、收藏与入歌单按钮、
//  标题歌手元数据缓存、小歌词窗（点击 / 左右滑 / 双击手势）、空态视图，
//  以及歌词加载与收藏切换。
//
//  2026-09-21 从 PlayerView.swift 原样搬出（纯搬家，无逻辑变更）。同族文件：
//    · Views/Player/PlayerView.swift                   — 视图壳：stored property + body 装配
//    · Views/Player/PlayerView+Artwork.swift           — 封面区视图 / 手势 / 封面加载
//    · Views/Player/PlayerView+PlaybackSupport.swift   — 睡眠定时、曲库加载、AirPlay
//
// target: ios-only（PlayerView 分片：消费端全在 iOS；Mac 侧为 MacPlayerView）
//
import AVKit
import SwiftUI

extension PlayerView {
    // MARK: - Title and Artist Section

    /// 分片：跨文件可见（原 private）。
    /// 版式在 PlayerTitleBlock（真机与帮助页演示共用）；这里只把标题/歌手元数据与动作换成参数。
    func titleAndArtistSection(track: Track) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            PlayerTitleBlock(
                title: track.displayTitle,
                artist: trackArtist.map { trackArtistDisplayName ?? ArtistNameNormalizer.displayName($0.name) },
                isFavorite: isCurrentTrackFavorite,
                isAligned: hasAlignedLyrics,
                canAlign: isLyricAlignmentAvailable,
                onTitleTap: titleNavigationAction(for: track),
                onArtistTap: artistNavigationAction,
                onLike: {
                    toggleFavorite()
                },
                onAlign: {
                    openLyricAlignment()
                },
                onAdd: {
                    showPlaylistDialog = true
                }
            )
            HStack(spacing: DesignTokens.space8) {
                RadioBadge()
                Spacer(minLength: DesignTokens.space0)
                // 播放页「…」菜单（T13）：与曲目菜单共用 RadioMenuContent。
                Menu {
                    RadioMenuContent(track: track)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .accessibilityLabel("radio_active".localized)
            }
            // 不可淡化/不可无缝格式明示（T6）：判定唯一入口 PlaybackFormatCapability
            FormatCapabilityNote(pathExtension: (track.path as NSString).pathExtension)
        }
    }

    /// 标题点按：有专辑元数据才跳专辑（无元数据时标题是纯文本，与真机一致）
    private func titleNavigationAction(for track: Track) -> (() -> Void)? {
        guard let album = trackAlbum else { return nil }
        return {
            let userInfo = ["album": album, "allTracks": allTracks] as [String: Any]
            NotificationCenter.default.post(name: .navigateToAlbumFromPlayer, object: nil, userInfo: userInfo)
        }
    }

    /// 歌手点按：有歌手元数据才跳艺术家（无元数据时整行不显示）
    private var artistNavigationAction: (() -> Void)? {
        guard let artist = trackArtist else { return nil }
        return {
            let userInfo = ["artist": artist, "allTracks": allTracks] as [String: Any]
            NotificationCenter.default.post(name: .navigateToArtistFromPlayer, object: nil, userInfo: userInfo)
        }
    }

    /// 标题/歌手按钮元数据缓存（切歌/首次出现时加载一次，替代 body 求值中同步 DB 读）
    /// 分片：跨文件可见（原 private）
    func loadTrackMetadata() {
        guard let currentTrack = playerEngine.currentTrack else {
            trackAlbum = nil
            trackArtist = nil
            trackArtistDisplayName = nil
            return
        }

        if let albumId = currentTrack.albumId {
            trackAlbum = try? LibraryReads.album(id: albumId)
        } else {
            trackAlbum = nil
        }

        if let artistId = currentTrack.artistId {
            let artist = try? LibraryReads.artist(id: artistId)
            trackArtist = artist
            trackArtistDisplayName = artist.map {
                (try? LibraryReads.artistDisplayName(forTrackStableId: currentTrack.stableId, fallbackArtistId: artistId)) ?? ArtistNameNormalizer.displayName($0.name)
            }
        } else {
            trackArtist = nil
            trackArtistDisplayName = nil
        }
    }

    /// 当前曲目的收藏态：唯一事实源 = FavoritesStore（切歌 / 别处改动经 store 订阅自动重绘）
    private var isCurrentTrackFavorite: Bool {
        guard let currentTrack = playerEngine.currentTrack else { return false }
        return favorites.isFavorite(currentTrack.stableId)
    }

    /// 当前曲目能否对齐（视图只读结果；判定在 LyricAlignmentActions）。
    private var isLyricAlignmentAvailable: Bool {
        guard let track = playerEngine.currentTrack else { return false }
        return LyricAlignmentActions.canOfferTimelineAnalysis(for: track, lyrics: currentLyrics)
    }

    /// 点击：先立刻给可见反馈（准备中 / 已在对齐 / 无同步歌词 / 歌词加载中），
    /// 可跑才走既有对齐流程（进度 / 取消 / 回退都在既有 sheet）。
    /// 判据唯一入口 = LyricAlignmentActions.handleEntryTap（不在这里另造一套判定）。
    private func openLyricAlignment() {
        guard let track = playerEngine.currentTrack else { return }
        LyricAlignmentActions.handleEntryTap(for: track, lyrics: currentLyrics, lyricsLoading: lyricsLoad.isLoading)
    }

    /// 刷新「已对齐过」标记（判据 = LyricAlignmentFeature.isAligned，经 Actions 收口）。
    /// 触发点：切歌 / 进入播放页 / 对齐产物变化（.lyricsDidChange）。
    func refreshAlignedLyricsState() {
        hasAlignedLyrics = LyricAlignmentActions.isAligned(for: playerEngine.currentTrack)
    }

    // MARK: - Mini Lyrics Section

    // 封面下方的小歌词窗口：三行（上一句/当前句/下一句），当前句放大 + 主题色
    // 点击/双击进全屏歌词；左右滑**不再挂在本视图上**（2026-09-22 整页手势接管：
    // 全页任意位置左滑=全屏歌词 / 右滑=歌词搜索，详见 PlayerView+PageGestures）
    /// 分片：跨文件可见（原 private）
    var lyricMiniSection: some View {
        LyricMiniSection(
            lyrics: currentLyrics,
            isLoading: lyricsLoad.isLoading
        )
        .padding(.horizontal, DesignTokens.space8)
        // 点击进全屏歌词页（普通视图 + onTapGesture：与 DragGesture 仲裁标准，
        // 不用 Button——Button 手势优先级高，快速右滑会误触发 tap 直接进歌词页）
        .onTapGesture {
            openLyricsSheet()
        }
        // 双击：进全屏歌词页并开启跟唱（跟唱只发生在全屏歌词页，小窗口空间小不做控制条）。
        // 与单击（仅进全屏歌词页）共存：双击优先，单击等双击窗口判定失败后触发（~0.3s 延迟可接受）；
        // 整页 DragGesture（simultaneous）不抢 tap：拖动无 tap，单击落在本视图上照旧。
        .highPriorityGesture(
            TapGesture(count: 2)
                .onEnded {
                    karaoke.setKaraokeOn(true)
                    openLyricsSheet()
                }
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            openLyricsSheet()
        }
    }

    /// 分片：跨文件可见（原 private）
    var emptyStateView: some View {
        VStack {
            Image(systemName: "music.note")
                .font(.system(size: DesignTokens.font60))
                .foregroundColor(.secondary)

            Text(Localized.noTrackSelected)
                .font(.headline)
                .foregroundColor(.secondary)
        }
    }

    /// 分片：跨文件可见（原 private）
    func loadLyrics() {
        guard let currentTrack = playerEngine.currentTrack else {
            // 无曲目：作废在途请求并立刻结束加载（否则面板会停在「正在加载歌词」）
            lyricsLoad.cancelAll()
            return
        }

        // 捕获发起时的歌曲身份：切歌后旧请求完成必须丢弃（网易云歌词耗时 2-10s，
        // 期间切歌会让旧结果覆盖新歌歌词，跟唱行号也随之错乱），与 loadCurrentArtwork 同款防护。
        // 加载态生命周期走 LyricsLoadState 唯一状态机（代次令牌）：结果陈旧不写回，
        // 任何出口都由 defer 交还 loading（旧实现的 guard 早退会把它留在 true）。
        let trackId = currentTrack.stableId
        let token = lyricsLoad.begin(trackId: trackId)

        Task {
            defer { lyricsLoad.finish(token) }
            let lyrics = await services.lyricsManager.getLyrics(for: currentTrack)

            await MainActor.run {
                // 切歌后当前歌曲已变，丢弃旧请求结果（新任务的令牌已接管 loading）
                guard lyricsLoad.finish(token), playerEngine.currentTrack?.stableId == trackId else { return }
                currentLyrics = lyrics
                // 跟唱模式歌词注入（LyricsView / 控制条共用 PlayerView 的 currentLyrics 数据源）
                karaoke.setLyrics(lyrics?.syncedLyrics ?? [])
            }
        }
    }

    private func toggleFavorite() {
        guard let currentTrack = playerEngine.currentTrack else { return }

        do {
            try appCoordinator.toggleFavorite(trackStableId: currentTrack.stableId)
        } catch {
            favorites.refresh()
            actionFeedback.didFail("feedback_favorite_failed".localized)
            AppLog.error(.ui, "Failed to toggle favorite: \(error)")
        }
    }
}
