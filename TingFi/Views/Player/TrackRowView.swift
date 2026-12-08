import SwiftUI

struct TrackRowView: View, @MainActor Equatable {
    @Environment(AppServices.self) private var services
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    // 1. Pass these in instead of observing PlayerEngine
    let track: Track
    let activeTrackId: String?
    let isAudioPlaying: Bool
    let artistName: String?
    /// 收藏态快照（宿主从 FavoritesStore 读后传入）。
    /// 本行被 TrackListView 以 `.equatable()` 包裹，`==` 必须带上它，否则收藏变化会被短路掉。
    let isFavorite: Bool

    let onTap: () -> Void
    let playlist: Playlist?
    let showDirectDeleteButton: Bool
    let onEnterBulkMode: (() -> Void)?

    @Environment(AppCoordinator.self) private var appCoordinator
    /// 收藏状态唯一事实源（写库失败时 refresh 回到真值，不保留乐观态）
    @Environment(FavoritesStore.self) private var favorites
    /// 动作结果反馈（唯一入口见 Views/Shared/ActionFeedback.swift）
    @Environment(ActionFeedbackCenter.self) private var actionFeedback

    // Internal state only (does not trigger external redraws)
    @State private var showPlaylistDialog = false
    @State private var artworkImage: UIImage?
    @State private var showDeleteConfirmation = false
    @State private var deleteSettings = DeleteSettings.load()

    // 2. Computed property is now based on passed params
    private var isCurrentlyPlaying: Bool {
        activeTrackId == track.stableId
    }

    // 3. Equatable Conformance: Prevents redraws when PlayerEngine updates time
    static func == (lhs: TrackRowView, rhs: TrackRowView) -> Bool {
        return lhs.track.stableId == rhs.track.stableId &&
            lhs.activeTrackId == rhs.activeTrackId &&
            lhs.isAudioPlaying == rhs.isAudioPlaying &&
            lhs.artistName == rhs.artistName &&
            lhs.isFavorite == rhs.isFavorite &&
            lhs.playlist?.id == rhs.playlist?.id
    }

    private func resolvedArtistName() -> String? {
        if let artistName, !artistName.isEmpty {
            return artistName
        }

        return try? LibraryReads.artistDisplayName(
            forTrackStableId: track.stableId,
            fallbackArtistId: track.artistId
        )
    }

    var body: some View {
        HStack(spacing: DesignTokens.space0) {
            // MARK: - Tappable Content Area
            HStack(spacing: DesignTokens.space12) {
                // Album artwork thumbnail
                ZStack {
                    RoundedRectangle(cornerRadius: DesignTokens.radius8)
                        .fill(Color.gray.opacity(0.2))
                        .frame(width: 60, height: 60)

                    if let image = artworkImage {
                        Image(uiImage: image)
                            .resizable().scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius8))
                    } else {
                        Image(systemName: "music.note")
                            .font(.title2)
                            .foregroundColor(.secondary)
                    }

                    if isCurrentlyPlaying {
                        RoundedRectangle(cornerRadius: DesignTokens.radius8)
                            .stroke(accentColor, lineWidth: 2)
                            .frame(width: 60, height: 60)
                    }
                }

                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    Text(track.displayTitle)
                        .font(.title3)
                        .fontWeight(.medium)
                        .foregroundColor(isCurrentlyPlaying ? accentColor : .primary)
                        .lineLimit(1)

                    if let resolvedArtistName = resolvedArtistName() {
                        Text(resolvedArtistName)
                            .font(.body)
                            .foregroundColor(isCurrentlyPlaying ? accentColor.opacity(0.8) : .secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                // Equalizer uses passed params
                if isCurrentlyPlaying {
                    let eqKey = "\(isAudioPlaying && isCurrentlyPlaying)-\(activeTrackId ?? "")"

                    EqualizerBarsExact(
                        color: accentColor,
                        isActive: isAudioPlaying && isCurrentlyPlaying,
                        isLarge: true,
                        trackId: activeTrackId
                    )
                    .id(eqKey)
                    .padding(.trailing, DesignTokens.space8)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }

            // MARK: - Menu / Action Area
            if showDirectDeleteButton {
                Button(action: {
                    removeFromPlaylist()
                }) {
                    Image(systemName: "trash")
                        .font(.title2)
                        .foregroundColor(.red)
                        .frame(width: 44, height: 44)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .overlay(Circle().stroke(.red.opacity(0.3), lineWidth: 1))
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.leading, DesignTokens.space8)
            } else {
                Menu {
                    if let onEnterBulkMode = onEnterBulkMode {
                        Button(action: { onEnterBulkMode() }) {
                            Label(Localized.select, systemImage: "checkmark.circle")
                        }
                    }

                    Button(action: {
                        do {
                            try appCoordinator.toggleFavorite(trackStableId: track.stableId)
                        } catch {
                            favorites.refresh()
                            actionFeedback.didFail("feedback_favorite_failed".localized)
                            AppLog.error(.ui, "Failed to toggle favorite: \(error)")
                        }
                    }) {
                        HStack {
                            Image(systemName: isFavorite ? "heart.slash" : "heart")
                            Text(isFavorite ? Localized.removeFromLikedSongs : Localized.addToLikedSongs)
                        }
                    }

                    if let artistId = track.artistId,
                       let artist = try? LibraryReads.artist(id: artistId),
                       let allArtistTracks = try? LibraryReads.tracks(artistId: artistId) {
                        NavigationLink(destination: ArtistDetailScreenWrapper(artistName: artist.name, allTracks: allArtistTracks)) {
                            Label(Localized.showArtistPage, systemImage: "person.circle")
                        }
                    }

                    Button(action: { showPlaylistDialog = true }) {
                        Label(Localized.addToPlaylistEllipsis, systemImage: "rectangle.stack.badge.plus")
                    }

                    // 歌词时间轴对齐（iOS 26+）：能力不足时整项隐藏，不是置灰
                    // track.path 是存储形态（相对 Documents/Music），存在性判断必须经 LibraryRoot 解析。
                    let audioExists = !track.path.isEmpty
                        && FileManager.default.fileExists(atPath: LibraryRoot.absolutePath(forStoredPath: track.path))
                    let canAlignLyrics = LyricAlignmentFeature.canOfferAlignment(
                        track: track,
                        fileExists: audioExists
                    )
                    let hasAlignedLyrics = LyricAlignmentFeature.isAligned(stableId: track.stableId)
                    if canAlignLyrics || hasAlignedLyrics {
                        Divider()
                        if canAlignLyrics {
                            Button {
                                startLyricAlignment()
                            } label: {
                                Label("lyrics.align.action".localized, systemImage: "waveform.badge.magnifyingglass")
                            }
                        }
                        if hasAlignedLyrics {
                            Button(role: .destructive) {
                                revertLyricAlignment()
                            } label: {
                                Label("lyrics.align.revert".localized, systemImage: "arrow.uturn.backward")
                            }
                        }
                    }

                    Button(action: { showDeleteConfirmation = true }) {
                        Label(Localized.deleteFile, systemImage: "trash")
                    }
                    .foregroundColor(.red)

                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .frame(height: 80)
        .padding(.horizontal, DesignTokens.space12)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius8)
                .fill(accentColor.opacity(0.12))
        )
        .sheet(isPresented: $showPlaylistDialog) {
            PlaylistSelectionView(track: track)
                .accentColor(accentColor)
        }
        .alert(Localized.deleteFile, isPresented: $showDeleteConfirmation) {
            Button(Localized.delete, role: .destructive) { deleteFile() }
            Button(Localized.cancel, role: .cancel) { }
        } message: {
            Text(Localized.deleteFileConfirmation(track.displayTitle))
        }
        .onAppear {
            if artworkImage == nil { loadArtwork() }
        }
        // 封面被重写（刮削保存 / 重刮）后 stableId 不变，@State 缓存不会自己失效 →
        // 按 stableId 命中才清本地缓存重取（对齐 Mac MacArtworkThumbnail 的做法）。
        .onReceive(NotificationCenter.default.publisher(for: .tingfiArtworkRefreshed)) { notification in
            guard (notification.object as? String) == track.stableId else { return }
            artworkImage = nil
            loadArtwork()
        }
    }

    private func loadArtwork() {
        Task {
            artworkImage = await services.artworkManager.getThumbnail(for: track)
        }
    }

    private func deleteFile() {
        Task {
            // 删除仪式（设置分支 / 删文件 / 删 DB 引用 / 通知刷新）见 TrackDeletionService
            let outcome = TrackDeletionService.delete(items: [TrackDeletionService.Item(track: track)])
            TrackDeletionFeedback.present(outcome, actionFeedback: actionFeedback)
        }
    }

    private func removeFromPlaylist() {
        guard let playlist = playlist, let playlistId = playlist.id else { return }
        Task {
            do {
                try appCoordinator.removeFromPlaylist(playlistId: playlistId, trackStableId: track.stableId)
                NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            } catch {
                actionFeedback.didFail("feedback_playlist_update_failed".localized)
                AppLog.error(.ui, "❌ Failed to remove from playlist: \(error)")
            }
        }
    }

    // MARK: - 歌词时间轴对齐

    /// 取歌词 → 复核判据 → 交给 controller（进度 / 结果 sheet 由根视图统一挂载）。
    private func startLyricAlignment() {
        Task { await LyricAlignmentActions.startAlignment(for: track) }
    }

    /// 恢复原歌词时间轴：删 aligned 产物 + 清缓存 + 通知刷新。
    private func revertLyricAlignment() {
        LyricAlignmentActions.revertAlignment(for: track)
    }
}
