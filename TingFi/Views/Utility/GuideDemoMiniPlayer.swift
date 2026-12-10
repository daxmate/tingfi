//
//  GuideDemoMiniPlayer.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示：收起播放页后露出的媒体库首页 + 底部迷你播放条）
//
//  用户 2026-12-10 指出：下拉收起播放页后底下只剩一层封面毛玻璃，与真实 App 不符。
//  真实行为是播放页下滑 → 露出媒体库首页（分区行）→ 底部悬浮正在播放的迷你条。
//  本文件按真实规格缩放到 200×434 沙盒（DemoPhoneMetrics.s）：
//    · DemoMiniPlayerBar ← PlayerOverlays.swift 的 MiniPlayerView（含底部内嵌进度条）
//    · DemoLibraryHome   ← LibraryView 首页分区行（复用 GuideDemoHomeRow，与媒体库演示同一套）
//  迷你条命中区 DemoMiniPlayerMetrics.barRect 与 GuideDemoState 的点按判定**共用同一份常量**，
//  画的和点的不会分家。演示与真实播放零耦合：只读 DemoSong，不注入 PlayerEngine。
//

import SwiftUI

// MARK: - 几何

/// 迷你播放条几何（真实 393×852 → 200×434 沙盒）
enum DemoMiniPlayerMetrics {
    /// 容器外边距 / 内容内边距（真实 12）
    static let horizontalInset = DemoPhoneMetrics.s(12)
    static let verticalPadding = DemoPhoneMetrics.s(12)
    /// 距手机底边的留白（真实由底部安全区提供；沙盒取同一 12 的视觉留白）
    static let bottomInset = DemoPhoneMetrics.s(12)
    /// 圆角（真实 16）
    static let corner = DemoPhoneMetrics.s(16)
    /// 封面（真实 60×60，圆角 8）
    static let cover = DemoPhoneMetrics.s(60)
    static let coverCorner = DemoPhoneMetrics.s(8)
    /// 封面 → 文字、右侧三键间距（真实 12）
    static let contentGap = DemoPhoneMetrics.s(12)
    /// 标题（.headline 观感）/ 艺人（.caption 观感）
    static let titleFont = DemoPhoneMetrics.s(17)
    static let artistFont = DemoPhoneMetrics.s(13)
    /// 三键视觉尺寸（.title3 / .title 填充图标的观感）
    static let backIcon = DemoPhoneMetrics.s(26)
    static let playIcon = DemoPhoneMetrics.s(30)
    /// 底部内嵌进度条（真实 2pt）
    static let progressHeight = DemoPhoneMetrics.s(2)

    /// 条身高度：封面 + 上下内边距
    static let barHeight = cover + verticalPadding * 2

    /// 整条命中区（tapPlayer 用它判「点到了迷你条」；与视图同一份矩形）
    static var barRect: CGRect {
        CGRect(
            x: horizontalInset,
            y: DemoPhoneMetrics.height - bottomInset - barHeight,
            width: DemoPhoneMetrics.width - horizontalInset * 2,
            height: barHeight
        )
    }
}

// MARK: - 迷你播放条

/// 底部迷你播放条：封面 + 标题/艺人 + 三键 + 底部内嵌进度条（真实 MiniPlayerView 的缩放复刻）。
/// 只渲染：点按由外壳 DragGesture 交给 GuideDemoState 按坐标判定（与播放页同一套做法）。
struct DemoMiniPlayerBar: View {
    let song: DemoSong
    let accentColor: Color
    /// 0…1 已播放比例（真实按 playbackTime / duration；演示固定一段）
    var progress: Double = 0.38

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            HStack(spacing: DemoMiniPlayerMetrics.contentGap) {
                cover

                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    Text(song.title)
                        .font(.system(size: DemoMiniPlayerMetrics.titleFont, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(song.artist)
                        .font(.system(size: DemoMiniPlayerMetrics.artistFont))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: DemoMiniPlayerMetrics.contentGap) {
                    Image(systemName: "backward.fill")
                        .font(.system(size: DemoMiniPlayerMetrics.backIcon))
                    Image(systemName: "pause.circle")
                        .font(.system(size: DemoMiniPlayerMetrics.playIcon))
                    Image(systemName: "forward.fill")
                        .font(.system(size: DemoMiniPlayerMetrics.backIcon))
                }
                .foregroundStyle(.primary)
            }
            .padding(.horizontal, DemoMiniPlayerMetrics.horizontalInset)
            .padding(.vertical, DemoMiniPlayerMetrics.verticalPadding)
        }
        .background(
            RoundedRectangle(cornerRadius: DemoMiniPlayerMetrics.corner)
                .fill(.regularMaterial)
                .opacity(0.98)
        )
        .overlay(alignment: .bottom) {
            progressBar
                .frame(height: DemoMiniPlayerMetrics.progressHeight)
        }
        .clipShape(RoundedRectangle(cornerRadius: DemoMiniPlayerMetrics.corner))
        .shadow(
            color: accentColor.opacity(0.3),
            radius: DemoPhoneMetrics.s(8),
            x: 0,
            y: DemoPhoneMetrics.s(4)
        )
    }

    /// 封面：真封面图；兜底灰底（演示永远有封面）
    private var cover: some View {
        DemoCoverArt(song: song, showsCaption: false)
            .frame(width: DemoMiniPlayerMetrics.cover, height: DemoMiniPlayerMetrics.cover)
            .background(
                RoundedRectangle(cornerRadius: DemoMiniPlayerMetrics.coverCorner)
                    .fill(Color.gray.opacity(0.2))
            )
            .clipShape(RoundedRectangle(cornerRadius: DemoMiniPlayerMetrics.coverCorner))
    }

    /// 底部内嵌进度条：左对齐、宽度按已播比例（真实 MiniPlayerProgressBar）
    private var progressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.2))
                Rectangle()
                    .fill(accentColor)
                    .frame(width: proxy.size.width * CGFloat(min(1, max(0, progress))))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 迷你条在沙盒里的定位层：随「播放页收起进度」从底边升起并淡入。
/// 沙盒（可交互）与自动分镜共用，避免两处各写一份几何。
struct DemoMiniPlayerLayer: View {
    let song: DemoSong
    let accentColor: Color
    /// 0…1 播放页收起进度（0 = 完全藏起，1 = 停在底部）
    let dismiss: Double

    private var progress: Double { min(1, max(0, dismiss)) }

    var body: some View {
        let rect = DemoMiniPlayerMetrics.barRect
        DemoMiniPlayerBar(song: song, accentColor: accentColor)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .offset(y: CGFloat(1 - progress) * (rect.height + DemoMiniPlayerMetrics.bottomInset))
            .opacity(progress)
    }
}

// MARK: - 媒体库首页

/// 播放页底下露出的媒体库首页：标题 + 4 个分区行（所有歌曲 / 我喜欢的音乐 / 播放列表 / 艺术家）。
/// 行复用 GuideDemoHomeRow（媒体库演示同一套缩放），整页随收起进度淡入并轻微上浮。
struct DemoLibraryHome: View {
    /// 0…1 播放页收起进度（0 = 被播放页完全盖住）
    let dismiss: Double
    let accentColor: Color

    private var palette: GuideDemoPalette { .light }
    private var progress: Double { min(1, max(0, dismiss)) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)

            Text("library".localized)
                .font(.system(size: GuideDemoUI.largeTitle, weight: .bold))
                .foregroundStyle(palette.primary)
                .demoPlace(x: GuideDemoUI.pagePad, y: 10, width: 150, height: 20)

            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let rect = GuideDemoLibraryMetrics.homeRow(index)
                GuideDemoHomeRow(
                    icon: row.icon,
                    title: row.title,
                    subtitle: row.subtitle,
                    tint: row.tint,
                    accentColor: accentColor
                )
                .demoPlace(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
        .opacity(progress)
        .offset(y: CGFloat(1 - progress) * DemoPhoneMetrics.s(16))
    }

    /// 首页分区行（真实默认顺序：所有歌曲 → 我喜欢的音乐 → 播放列表 → 艺术家）
    private var rows: [DemoLibraryRowSpec] {
        [
            DemoLibraryRowSpec(
                icon: "music.note",
                title: "all_songs".localized,
                subtitle: "songs_count".localized(with: 42),
                tint: accentColor
            ),
            DemoLibraryRowSpec(
                icon: "heart.fill",
                title: "liked_songs".localized,
                subtitle: "your_favorites".localized,
                tint: .red
            ),
            DemoLibraryRowSpec(
                icon: "music.note.list",
                title: "playlists".localized,
                subtitle: "your_playlists".localized,
                tint: .green
            ),
            DemoLibraryRowSpec(
                icon: "person.2.fill",
                title: "artists".localized,
                subtitle: "browse_by_artist".localized,
                tint: .purple
            ),
        ]
    }
}

/// 首页分区行的内容（与 GuideDemoLibraryPage 的首页行同文案、同配色）
private struct DemoLibraryRowSpec {
    let icon: String
    let title: String
    let subtitle: String
    let tint: Color
}
