//
//  GuideDemoLibraryScreens.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「媒体库 / 歌单」演示页；Mac 设置页不含帮助目录）
//
//  smart_source + smart_where 合并为一条演示（用户 2026-12-10 拍板「10 和 11 合并」）：
//  首页 → 播放列表 → 智能歌单四卡 → 详情；importFiles 单独一条：空曲库 → 打开文件 → 处理中 → 多一行 + toast。
//
//  2026-12-11 批 B 重写：**不再手绘 App 界面**。内容按真机 393×852 pt 排版（DemoPhoneCanvas，
//  整体缩放到 200×434 沙盒），页面主体全部调真机同一份组件：
//    · 首页        ← DemoLibraryHome（首屏同一份：LibraryHomeHeaderView + LibrarySectionRowView + 迷你条）
//    · 播放列表页  ← SmartPlaylistCardContent（真机 SmartPlaylistCardView 的版式）
//    · 智能歌单详情 / 导入后的列表行 ← TrackRowLabel（真机 TrackRowView / PlaylistTrackRowView 的行内容）
//    · 空曲库      ← LibraryEmptyStateView（真机叶子）
//    · 处理中横幅  ← LibraryProcessingBanner（真机 LibraryView 顶部横幅）
//    · toast       ← ActionFeedbackToastContent（真机反馈条本体）
//  演示只提供 demo 数据（DemoSong / DemoCoverArt / 纯构造 Track），不注入任何真实依赖。
//  画布整体 allowsHitTesting(false)：点按仍由外壳 DragGesture → GuideDemoFlow 按**真机 pt** 判定，
//  命中表 GuideDemoLibraryMetrics 与这里的排版读同一组常量。
//

import SwiftUI

// MARK: - 几何（真机 pt；绘制与命中同源）

/// 媒体库演示的真机几何。所有数字都是 393×852 画布里的真机尺寸，
/// 与画布内真组件使用的 DesignTokens / LibraryHomeLayout / TrackRowLabelLayout 对齐。
enum GuideDemoLibraryMetrics {
    /// 画布宽（真机 393）
    static let width = DemoPhoneMetrics.canvasWidth
    /// 导航条高（真机 inline 导航条 44）
    static let navHeight: CGFloat = 44
    /// 导航条顶（状态栏之下）
    static var navTop: CGFloat { DemoPhoneMetrics.safeAreaTop }
    /// 内容起始 y（导航条之下）
    static var contentTop: CGFloat { navTop + navHeight }
    /// 返回键触控目标边长（真机 44）
    static let backSide: CGFloat = 44
    /// 返回键左内边距（真机 8）
    static let backLeading = DesignTokens.space8
    /// 返回键命中区（演示自绘导航条的返回键；与绘制同一份）
    static var backRect: CGRect {
        CGRect(
            x: backLeading,
            y: navTop + (navHeight - backSide) / 2,
            width: backSide,
            height: backSide
        )
    }

    // MARK: 首页（DemoLibraryHome：LibraryHomeHeaderView + LibrarySectionRowView）

    /// 标题行高（真机 AppLogo 32 / .title 28pt 行高，取 34）
    static let homeHeaderHeight: CGFloat = 34
    /// 分区行图标格边长（真机 60，LibrarySectionRowView）
    static let homeIconSide: CGFloat = 60
    /// 分区行高（图标 60 + 上下各 16）
    static var homeRowHeight: CGFloat { homeIconSide + DesignTokens.space16 * 2 }
    /// 第一条分区行 top：状态栏 + 内容内边距 + 标题行 + 行间距
    static var homeFirstRowTop: CGFloat {
        DemoPhoneMetrics.safeAreaTop
            + LibraryHomeLayout.contentPadding
            + homeHeaderHeight
            + LibraryHomeLayout.rowSpacing
    }

    /// 首页第 index 条分区行命中区（上下各外扩半个行间距，容忍标题行 1–2pt 的字形差）
    static func homeRow(_ index: Int) -> CGRect {
        let top = homeFirstRowTop
            + CGFloat(index) * (homeRowHeight + LibraryHomeLayout.rowSpacing)
            - LibraryHomeLayout.rowSpacing / 2
        return CGRect(
            x: LibraryHomeLayout.contentPadding,
            y: top,
            width: width - LibraryHomeLayout.contentPadding * 2,
            height: homeRowHeight + LibraryHomeLayout.rowSpacing
        )
    }

    // MARK: 播放列表页（SmartPlaylistCardContent 两列网格）

    /// 分组标题 top（内容内边距之下）
    static var sectionTitleTop: CGFloat { contentTop + DesignTokens.space16 }
    /// 分组标题行高（.title3 20pt 行高约 24）
    static let sectionTitleHeight: CGFloat = 24
    /// 卡片网格 top：标题 + 标题与网格间距 12
    static var cardGridTop: CGFloat { sectionTitleTop + sectionTitleHeight + DesignTokens.space12 }
    /// 列间距（真机 playlistGridColumns spacing 8）
    static let cardColumnSpacing = DesignTokens.space8
    /// 行间距（真机 LazyVGrid spacing 16）
    static let cardRowSpacing = DesignTokens.space16
    /// 卡片文字块高（标题 headline + 2 + 计数 caption；网格用 .frame(height:) 钉住，绘制与命中同源）
    static let cardTitleBlockHeight: CGFloat = 40
    /// 卡片列宽（真机 361 宽 - 列间距 8 后两等分）
    static var cardColumnWidth: CGFloat {
        (width - LibraryHomeLayout.contentPadding * 2 - cardColumnSpacing) / 2
    }

    /// 卡片总高（方形封面 + 8 + 文字块）
    static var cardHeight: CGFloat { cardColumnWidth + DesignTokens.space8 + cardTitleBlockHeight }

    /// 第 index 张智能卡命中区（0…3，两列）
    static func smartCard(_ index: Int) -> CGRect {
        let column = index % 2
        let row = index / 2
        return CGRect(
            x: LibraryHomeLayout.contentPadding + CGFloat(column) * (cardColumnWidth + cardColumnSpacing),
            y: cardGridTop + CGFloat(row) * (cardHeight + cardRowSpacing),
            width: cardColumnWidth,
            height: cardHeight
        )
    }

    static func smartCardIndex(at point: CGPoint) -> Int? {
        (0 ..< 4).first { smartCard($0).contains(point) }
    }

    // MARK: 智能歌单详情（TrackRowLabel 行）

    /// 详情第 index 行命中区（导航条之下，行高真机 80）
    static func detailRow(_ index: Int) -> CGRect {
        CGRect(
            x: 0,
            y: contentTop + CGFloat(index) * TrackRowLabelLayout.rowHeight,
            width: width,
            height: TrackRowLabelLayout.rowHeight
        )
    }

    // MARK: 导入

    /// 处理中横幅高（ProgressView 12 + 上下各 6）
    static let bannerHeight: CGFloat = 25
    /// 空曲库内容 top：状态栏 + 内容内边距 + 标题行 + 行间距 + 空态 .padding(.top, 40)
    static var emptyStateTop: CGFloat {
        homeFirstRowTop + homeHeaderHeight + LibraryHomeLayout.rowSpacing + DesignTokens.space40
    }

    /// 「打开文件」按钮命中带（真机 pt）。
    /// 按钮在空态 VStack 的末尾，其 y 由多行文案的实际换行高度决定（随语言变化），
    /// 因此用一条**带宽**覆盖「步骤说明之后 → 次按钮之前」的整块区域，而不是钉死 44pt 高。
    static var importButtonBand: CGRect {
        CGRect(
            x: LibraryHomeLayout.contentPadding,
            y: emptyStateTop + 320,
            width: width - LibraryHomeLayout.contentPadding * 2,
            height: 110
        )
    }
}

// MARK: - 演示数据

/// 媒体库演示的纯构造数据：只服务演示卡，不进曲库、不碰数据库。
enum GuideDemoLibraryData {
    /// 三首演示曲目（纯构造 Track：stableId / title / path，其余可选字段省略）
    static let tracks: [Track] = DemoSong.all.map { song in
        Track(stableId: "guide-demo-(song.id)", title: song.title, path: "")
    }

    /// 导入后新增的那一行
    static var importedTrack: Track { tracks[0] }

    /// 导入中的文件名（演示文案，同 DemoSong 口径不进本地化目录）
    static var importedFileName: String { "\(DemoSong.all[0].title).mp3" }

    /// 智能卡计数（与旧演示一致：12 / 8 / 5 / 5）
    static func cardInfo(for kind: SmartPlaylistKind) -> SmartPlaylistCardInfo {
        let counts = [12, 8, 5, 5]
        let index = SmartPlaylistKind.allCases.firstIndex(of: kind) ?? 0
        return SmartPlaylistCardInfo(kind: kind, title: "", count: counts[index])
    }

    /// 智能卡封面：第一张给 4 张（2×2 拼贴），其余各 1 张（真机常见形态）
    static func covers(for index: Int) -> [DemoCoverArt] {
        if index == 0 {
            return DemoSong.all.map { DemoCoverArt(song: $0, showsCaption: false) }
        }
        return [DemoCoverArt(song: DemoSong.all[index], showsCaption: false)]
    }
}

// MARK: - 演示页（智能歌单）

struct GuideDemoLibraryPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    var body: some View {
        if step == 0 {
            // 首页就是首屏那份真组件画布（标题行 + 分区行 + 迷你条），这里不再重画
            DemoLibraryHome(dismiss: 1, accentColor: accentColor)
                .environment(\.appAccentColor, accentColor)
        } else {
            DemoPhoneCanvas {
                ZStack(alignment: .topLeading) {
                    Color(.systemBackground)
                    if step == 1 {
                        playlistsPage
                    } else {
                        detailPage
                    }
                }
                .environment(\.appAccentColor, accentColor)
            }
            // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoFlow）
            .allowsHitTesting(false)
        }
    }

    // MARK: 播放列表

    private var playlistsPage: some View {
        VStack(spacing: DesignTokens.space0) {
            navBar(title: Localized.playlists)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.space24) {
                    VStack(alignment: .leading, spacing: DesignTokens.space12) {
                        Text(Localized.playlistsSectionSmart)
                            .font(.title3.weight(.semibold))

                        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: DesignTokens.space16) {
                            ForEach(Array(SmartPlaylistKind.allCases.enumerated()), id: \.offset) { index, kind in
                                SmartPlaylistCardContent(
                                    info: GuideDemoLibraryData.cardInfo(for: kind),
                                    artworks: GuideDemoLibraryData.covers(for: index)
                                )
                                .frame(height: GuideDemoLibraryMetrics.cardHeight, alignment: .top)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: DesignTokens.space12) {
                        Text(Localized.playlistsSectionMine)
                            .font(.title3.weight(.semibold))

                        Text(Localized.noPlaylistsYet)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(LibraryHomeLayout.contentPadding)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, DemoPhoneMetrics.safeAreaTop)
    }

    private var gridColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: GuideDemoLibraryMetrics.cardColumnSpacing),
            GridItem(.flexible(), spacing: GuideDemoLibraryMetrics.cardColumnSpacing),
        ]
    }

    // MARK: 智能歌单详情

    private var detailPage: some View {
        VStack(spacing: DesignTokens.space0) {
            navBar(title: Localized.smartPlaylistTitle(selectedKind))
            VStack(spacing: DesignTokens.space0) {
                ForEach(Array(GuideDemoLibraryData.tracks.prefix(3).enumerated()), id: \.offset) { index, track in
                    TrackRowLabel(
                        track: track,
                        artistName: DemoSong.all[index].artist,
                        isCurrentlyPlaying: false,
                        isAudioPlaying: false,
                        activeTrackId: nil,
                        artwork: AnyView(DemoCoverArt(song: DemoSong.all[index], showsCaption: false))
                    )
                    .frame(height: TrackRowLabelLayout.rowHeight)
                    .padding(.horizontal, TrackRowLabelLayout.horizontalPadding)

                    if index < 2 {
                        Divider()
                    }
                }
            }
            Spacer(minLength: DesignTokens.space0)
        }
        .padding(.top, DemoPhoneMetrics.safeAreaTop)
    }

    /// 当前选中的智能歌单（外壳在点卡时写入 index）
    private var selectedKind: SmartPlaylistKind {
        let kinds = SmartPlaylistKind.allCases
        let index = min(max(flow.smartSelection, 0), kinds.count - 1)
        return kinds[index]
    }

    // MARK: 导航条（演示外壳：与真机 inline 导航条同字号/同高；真机是系统导航条）

    private func navBar(title: String) -> some View {
        ZStack {
            Text(title)
                .font(.headline)
                .lineLimit(1)

            HStack(spacing: DesignTokens.space0) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(
                        width: GuideDemoLibraryMetrics.backSide,
                        height: GuideDemoLibraryMetrics.backSide,
                        alignment: .leading
                    )
                    .padding(.leading, GuideDemoLibraryMetrics.backLeading)

                Spacer(minLength: DesignTokens.space0)
            }
        }
        .frame(height: GuideDemoLibraryMetrics.navHeight)
    }
}

// MARK: - 演示页（导入文件）

struct GuideDemoImportPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    var body: some View {
        DemoPhoneCanvas {
            ZStack(alignment: .topLeading) {
                Color(.systemBackground)

                if step == 0 {
                    emptyPage
                } else {
                    listPage
                }

                if let toast = flow.toast {
                    ActionFeedbackToastContent(
                        item: .message(tone: toast.isSuccess ? .success : .failure, text: toast.text),
                        accentColor: accentColor
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, DemoPhoneMetrics.safeAreaTop)
                }
            }
            .environment(\.appAccentColor, accentColor)
        }
        // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoFlow）
        .allowsHitTesting(false)
    }

    /// 空曲库：真机标题行 + LibraryEmptyStateView（真机叶子，唯一 A 类复用）
    private var emptyPage: some View {
        VStack(spacing: LibraryHomeLayout.rowSpacing) {
            header
            LibraryEmptyStateView(onImport: {}, onOpenGuide: {})
                .padding(.top, DesignTokens.space40)
                .padding(.horizontal, DesignTokens.space8)
        }
        .padding(LibraryHomeLayout.contentPadding)
        .padding(.top, DemoPhoneMetrics.safeAreaTop)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// 导入中 / 完成：真机顶部横幅 + 标题行 + 新增的那一行
    private var listPage: some View {
        VStack(spacing: DesignTokens.space0) {
            if flow.processing {
                LibraryProcessingBanner(
                    text: "\(Localized.processing): \(GuideDemoLibraryData.importedFileName)"
                )
            }

            ScrollView {
                VStack(spacing: LibraryHomeLayout.rowSpacing) {
                    header

                    TrackRowLabel(
                        track: GuideDemoLibraryData.importedTrack,
                        artistName: DemoSong.all[0].artist,
                        isCurrentlyPlaying: false,
                        isAudioPlaying: false,
                        activeTrackId: nil,
                        artwork: AnyView(DemoCoverArt(song: DemoSong.all[0], showsCaption: false))
                    )
                    .frame(height: TrackRowLabelLayout.rowHeight)
                    .padding(.horizontal, TrackRowLabelLayout.horizontalPadding)
                    .trackRowHighlight(accent: accentColor)
                }
                .padding(LibraryHomeLayout.contentPadding)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, DemoPhoneMetrics.safeAreaTop)
    }

    private var header: some View {
        LibraryHomeHeaderView(
            isConnecting: false,
            isConnected: false,
            onSearch: {},
            onStats: {},
            onSettings: {}
        )
    }
}
