//
//  RemotePlaybackView.swift
//  TingFi
//
//  T14（2026-12-11）iPhone「遥控 Mac」页：设备选择 / 连接状态 / 当前曲目 + 封面 +
//  进度 / 播放控制 / 音量 / 队列跳转 / 曲库搜索。
//
//  只遥控：本端不播放。若本机正在播放，进入页面先提示；用户可选择改用遥控
//  （暂停本机）或保留本机播放（遥控控件暂时禁用）。
//

// target: ios-only
#if os(iOS)
    import SwiftUI

    struct RemotePlaybackView: View {
        @Environment(RemotePlaybackController.self) private var controller
        @Environment(IOSPassiveSyncCenter.self) private var passiveSync
        @Environment(PlayerEngine.self) private var player

        @State private var showLocalConflict = false
        @State private var allowWhileLocalPlaying = false
        @State private var searchText = ""
        @State private var isEditingSeek = false
        @State private var seekValue: Double = 0

        private var controlsDisabled: Bool {
            player.isPlaying && !allowWhileLocalPlaying
        }

        var body: some View {
            List {
                deviceSection
                if controlsDisabled { localConflictSection }
                nowPlayingSection
                controlsSection
                queueSection
                searchSection
            }
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
            .navigationTitle("remote_playback_title".localized)
            // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
            .onAppear {
                controller.start()
                if player.isPlaying { showLocalConflict = true }
                syncSeekValue()
            }
            .onDisappear { controller.suspend() }
            .onChange(of: controller.snapshot?.position) { _, _ in syncSeekValue() }
            .onChange(of: passiveSync.state) { _, _ in
                controller.adoptExistingSessionIfAvailable()
            }
            .confirmationDialog(
                "remote_playback_local_playing_title".localized,
                isPresented: $showLocalConflict,
                titleVisibility: .visible
            ) {
                Button("remote_playback_switch_to_remote".localized) {
                    player.pause()
                    allowWhileLocalPlaying = true
                    controller.start()
                }
                Button("remote_playback_keep_local".localized) {
                    allowWhileLocalPlaying = false
                }
                Button(Localized.cancel, role: .cancel) {
                    allowWhileLocalPlaying = false
                }
            } message: {
                Text("remote_playback_local_playing_message".localized)
            }
        }

        // MARK: - 设备 / 连接

        private var deviceSection: some View {
            Section {
                if controller.pairedHosts.isEmpty {
                    Text("remote_playback_no_paired_mac".localized)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(
                        "remote_playback_device_section".localized,
                        selection: Binding(
                            get: { controller.selectedPeerID ?? "" },
                            set: { controller.select(peerID: $0) }
                        )
                    ) {
                        ForEach(controller.pairedHosts, id: \.peerID) { host in
                            Text(SyncDeviceList.displayName(host)).tag(host.peerID)
                        }
                    }
                }
                connectionRow
                if let errorKey = controller.lastErrorKey {
                    Text(errorKey.localized)
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("remote_playback_device_section".localized)
            } footer: {
                Text("remote_playback_footer".localized)
            }
            .glassClearRowBackground()
        }

        private var connectionRow: some View {
            HStack(spacing: DesignTokens.space10) {
                Circle()
                    .fill(connectionColor)
                    .frame(width: DesignTokens.space8, height: DesignTokens.space8)
                Text(connectionText)
                    .font(.callout)
                Spacer()
                switch controller.state {
                case .connected:
                    Button("remote_playback_disconnect".localized) {
                        controller.disconnect()
                    }
                case .disconnected:
                    Button("remote_playback_connect".localized) {
                        controller.start()
                    }
                case .connecting, .retrying:
                    Button(Localized.cancel, role: .cancel) {
                        controller.disconnect()
                    }
                }
            }
        }

        private var connectionColor: Color {
            switch controller.state {
            case .connected: return .green
            case .connecting, .retrying: return .orange
            case .disconnected: return .secondary
            }
        }

        private var connectionText: String {
            switch controller.state {
            case let .connected(hostName):
                return "remote_playback_connected".localized(with: hostName)
            case .connecting:
                return "remote_playback_connecting".localized
            case let .retrying(attempt):
                return "remote_playback_retrying".localized(with: attempt)
            case .disconnected:
                return "remote_playback_disconnected".localized
            }
        }

        private var localConflictSection: some View {
            Section {
                Label("remote_playback_local_conflict_banner".localized, systemImage: "iphone.radiowaves.left.and.right")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            .glassClearRowBackground()
        }

        // MARK: - 当前播放

        private var nowPlayingSection: some View {
            Section {
                if let track = controller.snapshot?.currentTrack {
                    HStack(spacing: DesignTokens.space12) {
                        artworkView(track)
                        VStack(alignment: .leading, spacing: DesignTokens.space4) {
                            Text(DisplayScriptNormalizer.display(track.title))
                                .font(.headline)
                                .lineLimit(2)
                            if let artist = track.artist, !artist.isEmpty {
                                Text(artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let album = track.album, !album.isEmpty {
                                Text(DisplayScriptNormalizer.display(album))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                } else {
                    Text("remote_playback_nothing_playing".localized)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("remote_playback_now_playing".localized)
            }
            .glassClearRowBackground()
        }

        @ViewBuilder
        private func artworkView(_ track: SyncPlaybackTrack) -> some View {
            if let data = track.artworkJPEG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: DesignTokens.space64, height: DesignTokens.space64)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius8))
            } else {
                RoundedRectangle(cornerRadius: DesignTokens.radius8)
                    .fill(.quaternary)
                    .frame(width: DesignTokens.space64, height: DesignTokens.space64)
                    .overlay {
                        Image(systemName: "music.note")
                            .foregroundStyle(.secondary)
                    }
            }
        }

        // MARK: - 控制

        private var controlsSection: some View {
            Section {
                if let snapshot = controller.snapshot, snapshot.currentTrack != nil {
                    Slider(
                        value: $seekValue,
                        in: 0 ... max(snapshot.currentTrack?.duration ?? 0, 0.001),
                        onEditingChanged: { editing in
                            isEditingSeek = editing
                            if !editing { controller.seek(to: seekValue) }
                        }
                    )
                    .disabled(controlsDisabled)

                    HStack {
                        Text(timeText(seekValue))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(timeText(snapshot.currentTrack?.duration ?? 0))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: DesignTokens.space24) {
                        Spacer()
                        Button {
                            controller.previous()
                        } label: {
                            Image(systemName: "backward.fill").font(.title2)
                        }
                        Button {
                            controller.toggle()
                        } label: {
                            Image(systemName: snapshot.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.largeTitle)
                        }
                        Button {
                            controller.next()
                        } label: {
                            Image(systemName: "forward.fill").font(.title2)
                        }
                        Spacer()
                    }
                    .buttonStyle(.plain)
                    .disabled(controlsDisabled)

                    HStack(spacing: DesignTokens.space10) {
                        Image(systemName: "speaker.fill")
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { controller.snapshot?.volume ?? 0 },
                                set: { controller.setVolume($0) }
                            ),
                            in: 0 ... 1
                        )
                        .disabled(controlsDisabled)
                        Image(systemName: "speaker.wave.3.fill")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("remote_playback_nothing_playing".localized)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("remote_playback_controls".localized)
            }
            .glassClearRowBackground()
        }

        // MARK: - 队列

        private var queueSection: some View {
            Section {
                if let queue = controller.snapshot?.queue, !queue.items.isEmpty {
                    ForEach(Array(queue.items.enumerated()), id: \.offset) { offset, track in
                        Button {
                            controller.jumpToQueueIndex(queue.offset + offset)
                        } label: {
                            HStack(spacing: DesignTokens.space10) {
                                if queue.currentIndex == queue.offset + offset {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.tint)
                                }
                                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                                    Text(DisplayScriptNormalizer.display(track.title))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let artist = track.artist, !artist.isEmpty {
                                        Text(artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(timeText(track.duration))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(controlsDisabled)
                    }
                } else {
                    Text("remote_playback_queue_empty".localized)
                        .foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("remote_playback_queue".localized)
                    Spacer()
                    if let total = controller.snapshot?.queue.total, total > 0 {
                        Text("\(total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .glassClearRowBackground()
        }

        // MARK: - 搜索

        private var searchSection: some View {
            Section {
                HStack(spacing: DesignTokens.space10) {
                    TextField("remote_playback_search_placeholder".localized, text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit { controller.search(query: searchText) }
                    Button {
                        controller.search(query: searchText)
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !controller.searchResults.isEmpty {
                    ForEach(Array(controller.searchResults.enumerated()), id: \.offset) { _, track in
                        Button {
                            controller.playTrack(
                                stableID: track.stableID,
                                queueStableIDs: controller.searchResults.map(\.stableID)
                            )
                        } label: {
                            HStack(spacing: DesignTokens.space10) {
                                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                                    Text(DisplayScriptNormalizer.display(track.title))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let artist = track.artist, !artist.isEmpty {
                                        Text(artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "play.circle")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .disabled(controlsDisabled)
                    }
                } else if !controller.searchResultQuery.isEmpty {
                    Text("remote_playback_search_empty".localized)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("remote_playback_search_section".localized)
            }
            .glassClearRowBackground()
        }

        // MARK: - 辅助

        private func syncSeekValue() {
            guard !isEditingSeek else { return }
            seekValue = controller.snapshot?.position ?? 0
        }

        private func timeText(_ seconds: Double) -> String {
            guard seconds.isFinite, seconds >= 0 else { return "0:00" }
            let total = Int(seconds.rounded(.down))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }
#endif
