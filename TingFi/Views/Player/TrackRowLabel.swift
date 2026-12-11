//
//  TrackRowLabel.swift
//  TingFi
//
// target: ios-only（曲目行内容层；真机 TrackRowView / PlaylistTrackRowView 与帮助页演示共用）
//
//  2026-12-11 从 TrackRowView 与 PlaylistTrackRowView 里**逐行相同**的那段原样拆出：
//  60×60 封面（灰底 + music.note 兜底 + 播放中描边）+ 标题 / 艺人 + 播放中均衡器。
//  分工：本组件只负责行内的「长什么样」；菜单、删除、收藏、封面加载、点按
//  （AppServices / AppCoordinator / FavoritesStore 依赖）全部留在各自的行壳里。
//  封面由调用方注入：真机送 Image(uiImage:)，演示送 DemoCoverArt；nil 则画 music.note
//  （与拆出前「没加载到封面」的兜底一致）。用 AnyView 而不是泛型闭包：真机封面是
//  Optional<UIImage>，泛型在 nil 时会退化成 Optional 视图、兜底分支反而进不去。
//
//  为什么抽：帮助页演示的智能歌单详情、导入后的列表行不再手绘，必须与真机同一份版式。
//
//  同族文件：Views/Player/TrackRowView.swift、Views/Playlists/PlaylistTrackRowView.swift
//

import SwiftUI

/// 曲目行的真机几何（真机行壳与演示画布共用一份：排版与命中不再各写一套数字）
enum TrackRowLabelLayout {
    /// 封面边长（真机 60）
    static let coverSide: CGFloat = 60
    /// 行高（真机 80）
    static let rowHeight: CGFloat = 80
    /// 行左右内边距（真机 12）
    static let horizontalPadding = DesignTokens.space12
    /// 行底色透明度（真机 0.12；trackRowHighlight 与演示共用）
    static let highlightOpacity: CGFloat = 0.12
}

/// 曲目行内容：封面 + 标题 / 艺人 + 播放中均衡器。
struct TrackRowLabel: View {
    let track: Track
    let artistName: String?
    let isCurrentlyPlaying: Bool
    let isAudioPlaying: Bool
    let activeTrackId: String?
    /// 封面内容（nil = 没加载到封面，画灰底 + music.note）
    let artwork: AnyView?

    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor

    init(
        track: Track,
        artistName: String?,
        isCurrentlyPlaying: Bool,
        isAudioPlaying: Bool,
        activeTrackId: String?,
        artwork: AnyView? = nil
    ) {
        self.track = track
        self.artistName = artistName
        self.isCurrentlyPlaying = isCurrentlyPlaying
        self.isAudioPlaying = isAudioPlaying
        self.activeTrackId = activeTrackId
        self.artwork = artwork
    }

    var body: some View {
        // 拆出前两个行组件都是「间距 0 的外层行壳 > 间距 12 的内容行」（菜单 / 删除在外层行壳）
        HStack(spacing: DesignTokens.space12) {
            artworkSection

            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                Text(track.displayTitle)
                    .font(.title3)
                    .fontWeight(.medium)
                    .foregroundColor(isCurrentlyPlaying ? accentColor : .primary)
                    .lineLimit(1)

                if let artistName, !artistName.isEmpty {
                    Text(artistName)
                        .font(.body)
                        .foregroundColor(isCurrentlyPlaying ? accentColor.opacity(0.8) : .secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if isCurrentlyPlaying {
                EqualizerBarsExact(
                    color: accentColor,
                    isActive: isAudioPlaying && isCurrentlyPlaying,
                    isLarge: true,
                    trackId: activeTrackId
                )
                .id("\(isAudioPlaying && isCurrentlyPlaying)-\(activeTrackId ?? "")")
                .padding(.trailing, DesignTokens.space8)
            }
        }
    }

    private var artworkSection: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.radius8)
                .fill(Color.gray.opacity(0.2))
                .frame(width: TrackRowLabelLayout.coverSide, height: TrackRowLabelLayout.coverSide)

            if let artwork {
                artwork
                    .frame(width: TrackRowLabelLayout.coverSide, height: TrackRowLabelLayout.coverSide)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius8))
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundColor(.secondary)
            }

            if isCurrentlyPlaying {
                RoundedRectangle(cornerRadius: DesignTokens.radius8)
                    .stroke(accentColor, lineWidth: 2)
                    .frame(width: TrackRowLabelLayout.coverSide, height: TrackRowLabelLayout.coverSide)
            }
        }
    }
}

extension View {
    /// TrackRowView 的行底色（真机与演示共用；PlaylistTrackRowView 没有底色）
    func trackRowHighlight(accent: Color) -> some View {
        background(
            RoundedRectangle(cornerRadius: DesignTokens.radius8)
                .fill(accent.opacity(TrackRowLabelLayout.highlightOpacity))
        )
    }
}
