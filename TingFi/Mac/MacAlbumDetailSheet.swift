//
//  MacAlbumDetailSheet.swift
//  TingFi
//
//  macOS 专辑详情 sheet（从 MacAlbumArtistViews 搬出以守 600 行预算）+ T15 封面搜索入口。
//

import SwiftUI

struct MacAlbumDetailSheet: View {
    let album: Album
    let tracks: [Track]
    let artistNameResolver: (Track) -> String?
    let onPlay: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showCoverSearch = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            HStack(spacing: DesignTokens.space12) {
                MacArtworkThumbnail(
                    track: MacArtworkResolver.representativeTrack(forAlbum: album),
                    size: 120,
                    cornerRadius: DesignTokens.radius10,
                    placeholderIcon: "square.stack"
                )
                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    Text(album.displayTitle)
                        .font(.title2)
                        .fontWeight(.bold)
                    if let albumArtist = album.albumArtist, !albumArtist.isEmpty {
                        Text(ArtistNameNormalizer.displayName(albumArtist))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                MacActionButton(
                    title: "album_cover_search".localized,
                    systemImage: "photo.badge.magnifyingglass"
                ) { showCoverSearch = true }
                MacActionButton(title: "play".localized, systemImage: "play.fill") { onPlay() }
                    .keyboardShortcut(.return)
                MacActionButton(title: "close".localized, systemImage: "xmark") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            List(tracks, id: \.stableId) { track in
                HStack {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    Spacer()
                    Text(artistNameResolver(track) ?? "")
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text(MacTimeFormat.format(duration(for: track)))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(minWidth: 480, minHeight: 360)
            .macSheetGlassListBackground()
        }
        .padding()
        .macSheetGlass()
        .sheet(isPresented: $showCoverSearch) {
            AlbumCoverSearchSheet(
                albumTitle: album.displayTitle,
                artistName: album.albumArtist ?? "",
                tracks: tracks
            )
        }
    }

    private func duration(for track: Track) -> TimeInterval {
        guard let ms = track.durationMs else { return 0 }
        return Double(ms) / 1000.0
    }
}
