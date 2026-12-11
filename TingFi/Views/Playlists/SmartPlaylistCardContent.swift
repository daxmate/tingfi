//
//  SmartPlaylistCardContent.swift
//  TingFi
//
// target: ios-only（歌单页智能卡内容；真机 SmartPlaylistCardView 与帮助页演示共用）
//
//  2026-12-11 从 SmartPlaylistCardView.body 原样拆出（视觉逐行搬运，取值改成参数）。
//  为什么拆：帮助页演示卡不再手绘复刻 App 界面，卡片的「长什么样」必须与真机同一份。
//  分工：本组件只负责版式（封面区图标 / 单封面 / 2×2 拼贴 + 标题 + 计数）；
//  取封面（SmartPlaylistStore.coverTracks + AppServices.artworkManager）留在真机卡里。
//  封面由调用方注入：真机送 Image(uiImage:)，演示送 DemoCoverArt（不注入 AppServices）。
//
//  同族文件：Views/Playlists/SmartPlaylistCardView.swift（真机卡壳：取数 + 无障碍 + .task）
//

import SwiftUI

/// 智能歌单卡的内容层：封面拼贴 + 标题 + 计数。
struct SmartPlaylistCardContent<Cover: View>: View {
    let info: SmartPlaylistCardInfo
    /// 已加载的封面（0…4 张）：数量决定图标 / 单封面 / 2×2 拼贴（决策见 SmartPlaylistUILogic）
    let artworks: [Cover]

    private var coverRadius: CGFloat {
        artworks.count >= 4 ? DesignTokens.radius6 : DesignTokens.radius12
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            // Artwork area, matching PlaylistCardView's square artwork geometry.
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .fill(Color.gray.opacity(0.2))
                    .aspectRatio(1, contentMode: .fit)

                switch SmartPlaylistUILogic.coverLayout(artworkCount: artworks.count) {
                case .icon:
                    Image(systemName: SmartPlaylistUILogic.iconName(for: info.kind))
                        .font(.system(size: DesignTokens.font40))
                        .foregroundColor(.secondary)
                case .single:
                    GeometryReader { geometry in
                        artworkView(at: 0, size: geometry.size.width)
                    }
                case .grid2x2:
                    GeometryReader { geometry in
                        let size = (geometry.size.width - 2) / 2
                        VStack(spacing: DesignTokens.space2) {
                            HStack(spacing: DesignTokens.space2) {
                                artworkView(at: 0, size: size)
                                artworkView(at: 1, size: size)
                            }
                            HStack(spacing: DesignTokens.space2) {
                                artworkView(at: 2, size: size)
                                artworkView(at: 3, size: size)
                            }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))

            // Text info
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(Localized.smartPlaylistTitle(info.kind))
                    .font(.headline)
                    .lineLimit(1)

                Text(SmartPlaylistUILogic.cardSubtitle(
                    kind: info.kind,
                    count: info.count,
                    songsFormat: Localized.smartSongsCount,
                    decadesFormat: Localized.smartDecadeCount
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func artworkView(at index: Int, size: CGFloat) -> some View {
        if index < artworks.count {
            artworks[index]
                .frame(width: size, height: size)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: coverRadius))
        } else {
            RoundedRectangle(cornerRadius: coverRadius)
                .fill(Color.gray.opacity(0.3))
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: "music.note")
                        .foregroundColor(.secondary)
                        .font(.system(size: size / 4))
                )
        }
    }
}
