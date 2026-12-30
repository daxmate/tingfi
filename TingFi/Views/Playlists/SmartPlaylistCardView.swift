//
//  SmartPlaylistCardView.swift
//  TingFi
//
//  Pinned card for one automatic playlist (自动歌单) on the playlist page.
//  Visually mirrors PlaylistCardView (square artwork area plus two text
//  lines) so the grid rows stay aligned, but carries no edit/delete
//  affordances — the smart cards are fixed and not user-editable.
//
//  SmartPlaylistUILogic holds the pure card decisions (icon / subtitle
//  mapping) so they can be unit-tested without localization or the database.
//

import SwiftUI

/// Pure UI decisions for the smart playlist cards.
enum SmartPlaylistUILogic {
    /// SF Symbol shown on the pinned card for each kind.
    static func iconName(for kind: SmartPlaylistKind) -> String {
        switch kind {
        case .recentAdded: return "clock"
        case .recentPlayed: return "clock.arrow.circlepath"
        case .topPlayed: return "flame"
        case .decades: return "calendar"
        }
    }

    /// 封面拼贴布局决策：0 张 → 图标；1-3 张 → 单封面；4 张 → 2×2 拼贴。
    static func coverLayout(artworkCount: Int) -> CoverLayout {
        switch artworkCount {
        case 0: return .icon
        case 1 ... 3: return .single
        default: return .grid2x2
        }
    }

    enum CoverLayout {
        case icon, single, grid2x2
    }

    /// Card badge: song count for track-based kinds, decade count for decades.
    /// Formatting is injected so the decision is testable without localization.
    static func cardSubtitle(
        kind: SmartPlaylistKind,
        count: Int,
        songsFormat: (Int) -> String,
        decadesFormat: (Int) -> String
    ) -> String {
        switch kind {
        case .decades:
            return decadesFormat(count)
        default:
            return songsFormat(count)
        }
    }
}

/// Pinned automatic-playlist card. `info.count` comes from
/// `SmartPlaylistStore.cardInfos()`; on failure the caller falls back to a
/// placeholder info with count 0 and the card still renders.
struct SmartPlaylistCardView: View {
    let info: SmartPlaylistCardInfo

    @Environment(AppServices.self) private var services
    @State private var artworks: [UIImage] = []
    @State private var didLoadCovers = false

    var body: some View {
        // 版式在 SmartPlaylistCardContent（真机与帮助页演示同一份）；这里只负责取封面。
        SmartPlaylistCardContent(info: info, artworks: coverImages)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Localized.smartPlaylistTitle(info.kind))
            .accessibilityAddTraits(.isButton)
            .task {
                await loadCovers()
            }
    }

    /// 已加载封面 → 组件吃的展示形态（真机送 UIImage，演示送 DemoCoverArt）
    private var coverImages: [AnyView] {
        artworks.map { artwork in
            AnyView(
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            )
        }
    }

    private func loadCovers() async {
        guard !didLoadCovers else { return }
        didLoadCovers = true
        guard let tracks = try? SmartPlaylistStore.mainLibraryCoverTracks(for: info.kind) else { return }
        var loaded: [UIImage] = []
        for track in tracks.prefix(4) {
            if let artwork = await services.artworkManager.getThumbnail(for: track, maxPixelSize: 256) {
                loaded.append(artwork)
            }
        }
        await MainActor.run {
            artworks = loaded
        }
    }
}
