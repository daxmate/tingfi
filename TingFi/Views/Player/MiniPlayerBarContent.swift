//
//  MiniPlayerBarContent.swift
//  TingFi
//
// target: ios-only（底部悬浮迷你播放条的纯展示层：真机 MiniPlayerView 与帮助页演示共用）
//
//  2026-12-10 从 PlayerOverlays.swift 的 MiniPlayerView 拆出（视觉结构逐行照搬，行为零变化）。
//  分工：MiniPlayerView 负责取数（PlayerEngine / 封面 / 手势 / 全屏展开 / 通知）；
//  本文件只负责「长什么样」。帮助页演示复用同一份版式，只喂 demo 数据 ——
//  真机改版式，演示自动跟随，不再手绘第二份封面尺寸/间距/材质。
//
//  2026-12-10 起演示侧也直接用它（GuideDemoMiniPlayer.swift 的 393×852 画布），
//  所以这里的每个尺寸都是**真机 pt**，不要为了演示改小。
//

import SwiftUI

/// 迷你播放条的几何（真机尺寸；圆角/间距仍走 DesignTokens）
enum MiniPlayerBarMetrics {
    /// 封面边长与圆角（真机 60×60 / r8）
    static let coverSide: CGFloat = 60
    static let coverCorner = DesignTokens.radius8
    /// 底部内嵌进度条高度（真机 2pt）
    static let progressHeight: CGFloat = 2
}

/// 迷你播放条的可视内容：封面槽 + 标题/艺人 + 三键 + 底部内嵌进度条。
/// 只渲染，不持有任何数据源；按钮动作由宿主给（演示侧传空实现）。
struct MiniPlayerBarContent<Artwork: View>: View {
    let title: String
    let artist: String?
    let isPlaying: Bool
    /// 0…1 已播放比例（真机按 playbackTime / duration；演示固定一段）
    let progressFraction: Double
    /// 封面内容（真机送 Image 或 music.note 兜底；演示送 DemoCoverArt）。
    /// 尺寸与裁切由本组件统一给，闭包只负责内容。
    private let artwork: () -> Artwork
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor

    init(
        title: String,
        artist: String?,
        isPlaying: Bool,
        progressFraction: Double,
        @ViewBuilder artwork: @escaping () -> Artwork,
        onPrevious: @escaping () -> Void,
        onPlayPause: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.progressFraction = progressFraction
        self.artwork = artwork
        self.onPrevious = onPrevious
        self.onPlayPause = onPlayPause
        self.onNext = onNext
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            HStack(spacing: DesignTokens.space12) {
                cover

                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if let artist {
                        Text(artist)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                // 空白留给标题而不是三键前的缝隙：标题在截断前拿到最多的宽度。
                .frame(maxWidth: .infinity, alignment: .leading)

                // 上一首 / 播放暂停 / 下一首。
                // buttonStyle(.plain) + 每键 contentShape：不让行的点按手势（真机=展开播放页）吞掉按键。
                HStack(spacing: DesignTokens.space12) {
                    Button(action: onPrevious) {
                        Image(systemName: "backward.fill")
                            .font(.title3)
                            .foregroundColor(.primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: onPlayPause) {
                        Image(systemName: isPlaying ? "pause.circle" : "play.circle")
                            .font(.title)
                            .foregroundColor(.primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: onNext) {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .foregroundColor(.primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            // 真机从 16 收到 12：窄屏上给标题和三键多留一点空间。
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space12)
            .background(
                // 很强的玻璃底
                RoundedRectangle(cornerRadius: DesignTokens.radius16)
                    .fill(.regularMaterial)
                    .opacity(0.98)
            )
            .overlay(
                // 进度条嵌在迷你条底板里
                VStack(spacing: DesignTokens.space0) {
                    Spacer()

                    MiniPlayerProgressFill(fraction: progressFraction, accentColor: accentColor)
                }
            )
            .cornerRadius(DesignTokens.radius16)
            .shadow(color: accentColor.opacity(0.3), radius: 8, x: 0, y: 4)
            .padding(.horizontal, DesignTokens.space12)
        }
    }

    /// 封面槽：灰底 + 内容 + 裁切（真机 60×60、圆角 8；内容由 artwork 闭包给）
    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: MiniPlayerBarMetrics.coverCorner)
                .fill(Color.gray.opacity(0.2))
                .frame(width: MiniPlayerBarMetrics.coverSide, height: MiniPlayerBarMetrics.coverSide)

            artwork()
                .frame(width: MiniPlayerBarMetrics.coverSide, height: MiniPlayerBarMetrics.coverSide)
                .clipShape(RoundedRectangle(cornerRadius: MiniPlayerBarMetrics.coverCorner))
        }
    }
}

/// 进度条纯展示叶：底 + 已播比例。
///
/// A render-only progress leaf. Scaling a full-width rectangle changes only
/// its transform; it does not resize the safe-area inset or ask the underlying
/// Library List to perform a collection diff on every playback tick.
struct MiniPlayerProgressFill: View {
    /// 0…1 已播放比例（调用方负责夹紧与非有限值兜底）
    let fraction: Double
    /// App 强调色（真机由环境值传入，演示直接给）
    let accentColor: Color

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))

            Rectangle()
                .fill(accentColor)
                .scaleEffect(x: CGFloat(fraction), y: 1, anchor: .leading)
                .animation(.linear(duration: 0.25), value: fraction)
        }
        .frame(height: MiniPlayerBarMetrics.progressHeight)
        .clipped()
    }
}
