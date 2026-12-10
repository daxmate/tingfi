//
//  GuideDemoLibraryScreens.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「媒体库 / 歌单」演示页；Mac 设置页不含帮助目录）
//
//  smart_source + smart_where 合并为一条演示（用户 2026-12-10 拍板「10 和 11 合并」）：
//  首页 → 播放列表 → 看智能歌单四张卡 → 进「最近播放」。
//  真实结构：首页是 NavigationStack + 分区行（iOS 没有 TabView），播放列表页第一个分组
//  就是「智能歌单」，四张固定卡没有「智能」角标（recon §3 / §4）。几何与点按共用 Metrics。
//

import SwiftUI

// MARK: - 几何

enum GuideDemoLibraryMetrics {
    static let contentX: CGFloat = GuideDemoUI.pagePad
    static let homeTop: CGFloat = 44
    static let homeRowGap: CGFloat = 5
    static let smartTop: CGFloat = 54
    static let cardWidth: CGFloat = 88
    static let cardHeight: CGFloat = 66
    static let cardColumnGap: CGFloat = 96
    static let cardRowGap: CGFloat = 72
    static let detailTop: CGFloat = 42
    static let detailRowHeight: CGFloat = 24

    static func homeRow(_ index: Int) -> CGRect {
        CGRect(
            x: contentX,
            y: homeTop + CGFloat(index) * (GuideDemoUI.homeRowHeight + homeRowGap),
            width: GuideDemoUI.contentWidth,
            height: GuideDemoUI.homeRowHeight
        )
    }

    static func smartCard(_ index: Int) -> CGRect {
        let column = index % 2
        let row = index / 2
        return CGRect(
            x: contentX + CGFloat(column) * cardColumnGap,
            y: smartTop + CGFloat(row) * cardRowGap,
            width: cardWidth,
            height: cardHeight
        )
    }

    static func smartCardIndex(at point: CGPoint) -> Int? {
        (0 ..< 4).first { smartCard($0).contains(point) }
    }

    static func detailRow(_ index: Int) -> CGRect {
        CGRect(
            x: contentX,
            y: detailTop + CGFloat(index) * detailRowHeight,
            width: GuideDemoUI.contentWidth,
            height: detailRowHeight
        )
    }
}

// MARK: - 页面

struct GuideDemoLibraryPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    private var palette: GuideDemoPalette { .light }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)
            switch step {
            case 0:
                home
            case 1:
                playlists
            default:
                detail
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    // MARK: 首页

    private var home: some View {
        ZStack(alignment: .topLeading) {
            Text("library".localized)
                .font(.system(size: GuideDemoUI.largeTitle, weight: .bold))
                .foregroundStyle(palette.primary)
                .demoPlace(x: GuideDemoUI.pagePad, y: 10, width: 150, height: 20)

            Image(systemName: "magnifyingglass")
                .font(.system(size: GuideDemoUI.iconRow, weight: .medium))
                .foregroundStyle(accentColor)
                .demoPlace(x: 174, y: 10, width: 18, height: 20, alignment: .center)

            ForEach(Array(homeRows.enumerated()), id: \.offset) { index, row in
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
    }

    private var homeRows: [HomeRowSpec] {
        [
            HomeRowSpec(
                icon: "music.note",
                title: "all_songs".localized,
                subtitle: "songs_count".localized(with: 42),
                tint: accentColor
            ),
            HomeRowSpec(
                icon: "heart.fill",
                title: "liked_songs".localized,
                subtitle: "your_favorites".localized,
                tint: .red
            ),
            HomeRowSpec(
                icon: "music.note.list",
                title: "playlists".localized,
                subtitle: "your_playlists".localized,
                tint: .green
            ),
            HomeRowSpec(
                icon: "person.2.fill",
                title: "artists".localized,
                subtitle: "browse_by_artist".localized,
                tint: .purple
            ),
        ]
    }

    // MARK: 播放列表

    private var playlists: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "playlists".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            GuideDemoSectionHeader(
                text: "playlists_section_smart".localized,
                palette: palette,
                y: 40
            )

            ForEach(Array(SmartCardSpec.all.enumerated()), id: \.offset) { index, card in
                let rect = GuideDemoLibraryMetrics.smartCard(index)
                smartCard(card)
                    .demoPlace(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            }

            GuideDemoSectionHeader(
                text: "playlists_section_mine".localized,
                palette: palette,
                y: 200
            )

            Text("no_playlists_yet".localized)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.secondary)
                .demoPlace(x: GuideDemoUI.pagePad, y: 214, width: GuideDemoUI.contentWidth, height: 12)
        }
    }

    private func smartCard(_ card: SmartCardSpec) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            ZStack {
                RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                    .fill(Color(hex: "C7C7CC").opacity(0.35))
                Image(systemName: card.icon)
                    .font(.system(size: GuideDemoUI.iconCard, weight: .regular))
                    .foregroundStyle(palette.secondary)
            }
            .frame(width: 40, height: 40)

            Text(card.title)
                .font(.system(size: GuideDemoUI.cardTitle))
                .foregroundStyle(palette.primary)
                .lineLimit(1)

            Text(card.count)
                .font(.system(size: GuideDemoUI.cardCount))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
        }
    }

    // MARK: 智能歌单详情

    private var detail: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: SmartCardSpec.all[flow.smartSelection].title,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            ForEach(Array(DemoSong.all.prefix(3).enumerated()), id: \.offset) { index, song in
                let rect = GuideDemoLibraryMetrics.detailRow(index)
                songRow(song)
                    .demoPlace(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            }
        }
    }

    private func songRow(_ song: DemoSong) -> some View {
        HStack(spacing: DesignTokens.space6) {
            RoundedRectangle(cornerRadius: GuideDemoUI.quoteCorner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [song.palette.haze, song.palette.cool],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 14, height: 14)

            VStack(alignment: .leading, spacing: DesignTokens.space0) {
                Text(song.title)
                    .font(.system(size: GuideDemoUI.hint))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.system(size: GuideDemoUI.tiny))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: DesignTokens.space0)
        }
        .padding(.horizontal, GuideDemoUI.pagePad)
        .frame(height: GuideDemoLibraryMetrics.detailRowHeight)
    }
}

// MARK: - 行数据

private struct HomeRowSpec {
    let icon: String
    let title: String
    let subtitle: String
    let tint: Color
}

private struct SmartCardSpec {
    let icon: String
    let title: String
    let count: String

    static let all: [SmartCardSpec] = [
        SmartCardSpec(
            icon: "clock",
            title: "smart_recent_added".localized,
            count: "smart_songs_count".localized(with: 12)
        ),
        SmartCardSpec(
            icon: "clock.arrow.circlepath",
            title: "smart_recent_played".localized,
            count: "smart_songs_count".localized(with: 8)
        ),
        SmartCardSpec(
            icon: "flame",
            title: "smart_top_played".localized,
            count: "smart_songs_count".localized(with: 5)
        ),
        SmartCardSpec(
            icon: "calendar",
            title: "smart_decades".localized,
            count: "smart_decade_count".localized(with: 5)
        ),
    ]
}

// MARK: - 导入

struct GuideDemoImportPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    private var palette: GuideDemoPalette { .light }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)

            Text("library".localized)
                .font(.system(size: GuideDemoUI.largeTitle, weight: .bold))
                .foregroundStyle(palette.primary)
                .demoPlace(x: GuideDemoUI.pagePad, y: 10, width: 150, height: 20)

            if step == 0 {
                emptyState
            } else {
                libraryList
            }

            if let toast = flow.toast {
                GuideDemoToastView(toast: toast)
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    private var emptyState: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.12))
                    .frame(width: 25, height: 25)
                Image(systemName: "music.note")
                    .font(.system(size: GuideDemoUI.iconSmall, weight: .medium))
                    .foregroundStyle(accentColor)
            }
            .offset(x: 87.5, y: 118)

            Text("library_empty_title".localized)
                .font(.system(size: GuideDemoUI.rowTitle, weight: .semibold))
                .foregroundStyle(palette.primary)
                .demoPlace(x: 16, y: 152, width: 168, height: 12, alignment: .center)

            Text("library_empty_subtitle".localized)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.secondary)
                .demoPlace(x: 16, y: 168, width: 168, height: 10, alignment: .center)

            Text("library_empty_import_button".localized)
                .font(.system(size: GuideDemoUI.chipLabel, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(
                    width: GuideDemoSettingsMetrics.importButton.width,
                    height: GuideDemoSettingsMetrics.importButton.height,
                    alignment: .center
                )
                .background(
                    RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                        .fill(accentColor)
                )
                .offset(
                    x: GuideDemoSettingsMetrics.importButton.minX,
                    y: GuideDemoSettingsMetrics.importButton.minY
                )
        }
    }

    private var libraryList: some View {
        ZStack(alignment: .topLeading) {
            if flow.processing {
                HStack(spacing: DesignTokens.space4) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .scaleEffect(0.45)
                        .frame(width: 8, height: 8)
                    Text("\(Localized.processing): \(DemoSong.all[0].title).mp3")
                        .font(.system(size: GuideDemoUI.tiny))
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                    Spacer(minLength: DesignTokens.space0)
                }
                .padding(.horizontal, GuideDemoUI.pagePad)
                .frame(width: DemoPhoneMetrics.width, height: 16)
                .background(accentColor.opacity(0.05))
                .offset(y: GuideDemoUI.navHeight)
            }

            SongMiniRow(song: DemoSong.all[0], palette: palette)
                .offset(x: GuideDemoUI.pagePad, y: 84)
        }
    }
}

private struct SongMiniRow: View {
    let song: DemoSong
    let palette: GuideDemoPalette

    var body: some View {
        HStack(spacing: DesignTokens.space8) {
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusIcon, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [song.palette.haze, song.palette.cool],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: GuideDemoUI.homeIconBox, height: GuideDemoUI.homeIconBox)

            VStack(alignment: .leading, spacing: DesignTokens.space0) {
                Text(song.title)
                    .font(.system(size: GuideDemoUI.hint))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.system(size: GuideDemoUI.tiny))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: DesignTokens.space0)
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(width: GuideDemoUI.contentWidth, height: 34)
        .background(
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(palette.card)
        )
    }
}
