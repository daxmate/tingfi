import SwiftUI
struct PlaylistManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppCoordinator.self) private var appCoordinator
    /// 动作结果反馈（唯一入口见 Views/Shared/ActionFeedback.swift）
    @Environment(ActionFeedbackCenter.self) private var actionFeedback
    @State private var playlists: [Playlist] = []
    @State private var playlistToDelete: Playlist?
    @State private var showDeleteConfirmation = false

    var body: some View {
        NavigationView {
            VStack(spacing: DesignTokens.space20) {
                if playlists.isEmpty {
                    VStack(spacing: DesignTokens.space16) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: DesignTokens.font40))
                            .foregroundColor(.secondary)

                        Text(Localized.noPlaylistsYet)
                            .font(.headline)

                        Text(Localized.createPlaylistsInstruction)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(playlists, id: \.id) { playlist in
                            HStack {
                                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                                    Text(playlist.title)
                                        .font(.headline)

                                    Text(Localized.createdDate(formatDate(Date(timeIntervalSince1970: TimeInterval(playlist.createdAt)))))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                Button(action: {
                                    playlistToDelete = playlist
                                    showDeleteConfirmation = true
                                }) {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                            .padding(.vertical, DesignTokens.space4)
                        }
                    }
                }
            }
            .padding()
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .playlists)
            }
            .navigationTitle(Localized.managePlaylists)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(Localized.done) {
                        dismiss()
                    }
                }
            }
        }
        .alert(Localized.deletePlaylist, isPresented: $showDeleteConfirmation) {
            Button(Localized.delete, role: .destructive) {
                deletePlaylist()
            }
            Button(Localized.cancel, role: .cancel) { }
        } message: {
            if let playlist = playlistToDelete {
                Text(Localized.deletePlaylistConfirmation(playlist.title))
            }
        }
        .onAppear {
            loadPlaylists()
        }
        // 歌单增删改（本页删除 / 其它面新建）→ 重拉，列表不靠本地 removeAll 的一致性。
        .onReceive(NotificationCenter.default.publisher(for: .playlistsChanged)) { _ in
            loadPlaylists()
        }
        // 本页是 sheet（根 overlay 被盖住）→ 复用同一个提示条修饰器，失败原因才看得见。
        .actionFeedbackToast()
    }

    private func loadPlaylists() {
        do {
            playlists = try LibraryReads.playlists()
        } catch {
            AppLog.error(.ui, "Failed to load playlists: \(error)")
        }
    }

    private func deletePlaylist() {
        guard let playlist = playlistToDelete,
              let playlistId = playlist.id else { return }

        do {
            try appCoordinator.deletePlaylist(playlistId: playlistId)
            playlists.removeAll { $0.id == playlistId }
            playlistToDelete = nil
        } catch {
            actionFeedback.didFail("feedback_playlist_delete_failed".localized)
            AppLog.error(.ui, "Failed to delete playlist: \(error)")
        }
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}
