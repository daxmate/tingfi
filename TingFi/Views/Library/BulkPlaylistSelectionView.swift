import SwiftUI

// MARK: - Bulk Selection Components

struct BulkPlaylistSelectionView: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor
    let trackIds: [String]
    let onComplete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppCoordinator.self) private var appCoordinator
    /// 动作结果反馈（唯一入口见 Views/Shared/ActionFeedback.swift）
    @Environment(ActionFeedbackCenter.self) private var actionFeedback
    @State private var playlists: [Playlist] = []
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var settings = DeleteSettings.load()

    var body: some View {
        NavigationView {
            VStack(spacing: DesignTokens.space20) {
                VStack(spacing: DesignTokens.space8) {
                    Text(Localized.addToPlaylist)
                        .font(.title2)
                        .fontWeight(.semibold)

                    Text(Localized.songsCountOnly(trackIds.count))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                if playlists.isEmpty {
                    VStack(spacing: DesignTokens.space16) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: DesignTokens.font40))
                            .foregroundColor(.secondary)

                        Text(Localized.noPlaylistsYet)
                            .font(.headline)

                        Text(Localized.createFirstPlaylist)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(playlists, id: \.id) { playlist in
                            Button(action: {
                                addToPlaylist(playlist)
                            }) {
                                HStack {
                                    Image(systemName: "music.note.list")
                                        .foregroundColor(accentColor)

                                    Text(playlist.title)
                                        .foregroundColor(.primary)

                                    Spacer()

                                    Image(systemName: "plus.circle")
                                        .foregroundColor(accentColor)
                                }
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                }

                Button(Localized.createNewPlaylist) {
                    showCreatePlaylist = true
                }
                .buttonStyle(.borderedProminent)
                .padding()
            }
            .padding()
            // 封面毛玻璃底（分组底在玻璃生效时隐藏，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .playlists)
            }
            .navigationBarTitleDisplayMode(.inline)
            // 真透明导航栏（与歌单页同款：背景让路给封面玻璃）
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(Localized.cancel) {
                        dismiss()
                    }
                }
            }
        }
        .alert(Localized.createPlaylist, isPresented: $showCreatePlaylist) {
            TextField(Localized.playlistNamePlaceholder, text: $newPlaylistName)
            Button(Localized.create) {
                createPlaylist()
            }
            .disabled(newPlaylistName.isEmpty)
            Button(Localized.cancel, role: .cancel) { }
        } message: {
            Text(Localized.enterPlaylistName)
        }
        .onAppear {
            loadPlaylists()
        }
    }

    private func loadPlaylists() {
        do {
            playlists = try LibraryReads.playlists()
        } catch {
            AppLog.error(.ui, "Failed to load playlists: \(error)")
        }
    }

    private func createPlaylist() {
        guard !newPlaylistName.isEmpty else { return }

        do {
            let playlist = try appCoordinator.createPlaylist(title: newPlaylistName)
            playlists.append(playlist)
            newPlaylistName = ""

            // Automatically add the tracks to the new playlist（逐首失败不阻断其余，最后统一反馈）
            if let playlistId = playlist.id {
                let result = addAllTracks(to: playlistId)
                if result.added > 0 {
                    actionFeedback.didSucceed(
                        "feedback_added_to_playlist".localized(with: result.added)
                    )
                }
                if result.failed > 0 {
                    actionFeedback.didFail("feedback_playlist_update_failed".localized)
                }
            }

            onComplete()
            dismiss()
        } catch {
            actionFeedback.didFail("feedback_playlist_create_failed".localized)
            AppLog.error(.ui, "Failed to create playlist: \(error)")
        }
    }

    private func addToPlaylist(_ playlist: Playlist) {
        guard let playlistId = playlist.id else {
            return
        }

        let result = addAllTracks(to: playlistId)
        if result.added > 0 {
            actionFeedback.didSucceed("feedback_added_to_playlist".localized(with: result.added))
        }
        if result.failed > 0 {
            actionFeedback.didFail("feedback_playlist_update_failed".localized)
        }

        onComplete()
        dismiss()
    }

    /// 逐首加入（addToPlaylist 自带「已在歌单 → 跳过」判据），返回成功/失败计数：
    /// 单首失败不阻断整批，反馈在调用点统一给一次（批 5 / C）。
    private func addAllTracks(to playlistId: Int64) -> (added: Int, failed: Int) {
        var added = 0
        var failed = 0
        for trackId in trackIds {
            do {
                try appCoordinator.addToPlaylist(playlistId: playlistId, trackStableId: trackId)
                added += 1
            } catch {
                failed += 1
                AppLog.error(.ui, "Failed to add \(trackId) to playlist: \(error)")
            }
        }
        return (added, failed)
    }
}
