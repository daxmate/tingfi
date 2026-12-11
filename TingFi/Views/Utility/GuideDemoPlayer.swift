//
//  GuideDemoPlayer.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 可交互演示的播放页；Mac 设置页不含帮助目录）
//
//  200×434 手机沙盒里的「真实播放页」：内容按真机 393×852 排版（DemoPhoneCanvas）后整体缩放，
//  结构全部复用真机组件（PlayerArtworkTile / PlayerTitleBlock / PlayerMiniLyricsContent /
//  PlayerProgressContent / PlayerTransportRow / PlayerToolRow），演示只补 demo 数据与
//  「当前/下一首」的滑动包装。播放页 / 全屏歌词 / 歌词搜索三个页面都在这里，
//  跟唱层在 GuideDemoKaraoke，自动分镜在 GuideDemoScenes。
//  命中表 DemoPlayerChrome 与画布内真组件同源（真机 pt）；状态由 GuideDemoState 持有。
//

import SwiftUI

// MARK: - 毛玻璃底

/// 演示卡的毛玻璃底：封面拉伸填满 → 模糊 18 + 饱和度 1.6 → 黑 0.34。
struct DemoPhoneBackdrop: View {
    let song: DemoSong

    var body: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.6
            ZStack {
                DemoCoverArt(song: song, showsCaption: false)
                    .frame(width: side, height: side)
                    .blur(radius: 18)
                    .saturation(1.6)
                Color.black.opacity(0.34)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }
}

/// 换歌时两层底色交叉淡入（与封面同一进度，不硬切）
struct DemoPhoneBackdropPair: View {
    let song: DemoSong
    var incoming: DemoSong?
    var slide: Double

    var body: some View {
        ZStack {
            DemoPhoneBackdrop(song: song)
                .opacity(1 - slide)
            if let incoming {
                DemoPhoneBackdrop(song: incoming)
                    .opacity(slide)
            }
        }
    }
}

// MARK: - 播放页卡片

/// 播放页：**真机 393×852 排版 + 整体缩放**（DemoPhoneCanvas），内容全部复用真机组件：
/// 封面块 PlayerArtworkTile、标题块 PlayerTitleBlock、小歌词窗 PlayerMiniLyricsContent、
/// 进度/时间 PlayerProgressContent、三键 PlayerTransportRow、展开四键 PlayerToolRow。
/// 演示只提供 demo 数据与「当前/下一首」的滑动包装；点按仍由外壳手势按坐标判定
/// （画布整体 allowsHitTesting(false)，真组件里的按钮不会被点到）。
struct DemoPlayerCard: View {
    let song: DemoSong
    var incoming: DemoSong?
    /// 0…1 切歌滑出进度（当前曲目滑出、下一首从反侧滑入）
    var slide: Double = 0
    /// 0…1 更多控制面板展开进度（驱动面板高度与淡入）
    var panel: Double = 0
    var orderMode: PlaybackOrderMode = .sequential
    /// 分镜里顺序键的点按环（0…1）
    var orderTap: Double = 0
    var panelPressed: Int?
    var accentColor: Color = .white

    var body: some View {
        DemoPhoneCanvas {
            ZStack(alignment: .topLeading) {
                page(for: song)
                    .offset(x: -CGFloat(slide) * DemoPhoneMetrics.canvasWidth * 0.55)
                    .opacity(1 - slide)
                if let incoming {
                    page(for: incoming)
                        .offset(x: CGFloat(1 - slide) * DemoPhoneMetrics.canvasWidth * 0.55)
                        .opacity(slide)
                }
                orderTapRing
            }
            .frame(width: DemoPhoneMetrics.canvasWidth, height: DemoPhoneMetrics.canvasHeight)
        }
        // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoState）
        .allowsHitTesting(false)
        // 手机样机：按默认字号排版（真机播放页字号由 Dynamic Type 驱动，演示固定一档便于命中）
        .dynamicTypeSize(.large)
        // 播放页压在深色封面毛玻璃上：用深色解析真组件的动态色（primary/secondary/材质）
        .environment(\.colorScheme, .dark)
        .environment(\.appAccentColor, accentColor)
    }

    // MARK: 页面

    private func page(for song: DemoSong) -> some View {
        let containerWidth = DemoPhoneMetrics.canvasWidth
        let inset = PlayerChromeLayout.horizontalInset(containerWidth: containerWidth)
        return VStack(spacing: DesignTokens.space0) {
            VStack(spacing: PlayerChromeLayout.headerSpacing) {
                PlayerArtworkTile(size: PlayerChromeLayout.artworkSide(containerWidth: containerWidth)) {
                    DemoCoverArt(song: song)
                }

                PlayerTitleBlock(
                    title: song.title,
                    artist: song.artist,
                    onLike: {},
                    onAlign: {},
                    onAdd: {}
                )
            }

            Spacer(minLength: PlayerChromeLayout.minSpacer)

            PlayerMiniLyricsContent(
                previous: song.lyrics[0],
                current: song.lyrics[2],
                next: song.lyrics[3],
                activeIndex: 0
            )
            // 真机 lyricMiniSection 在外层还有 8pt 内边距（PlayerView+TitleAndLyrics），演示照抄同一层级
            .padding(.horizontal, DesignTokens.space8)

            Spacer(minLength: PlayerChromeLayout.minSpacer)

            controls(for: song)
        }
        .padding(.horizontal, inset)
        .padding(.top, DemoPhoneMetrics.safeAreaTop + PlayerChromeLayout.verticalPadding)
        .padding(.bottom, DemoPhoneMetrics.homeIndicator + PlayerChromeLayout.verticalPadding)
        .frame(width: containerWidth, height: DemoPhoneMetrics.canvasHeight)
    }

    private func controls(for song: DemoSong) -> some View {
        VStack(spacing: PlayerChromeLayout.controlStackSpacing) {
            PlayerProgressContent(
                progress: DemoPlayerChrome.progressFraction,
                elapsed: DemoPlayerChrome.elapsed,
                duration: DemoPlayerChrome.duration(of: song)
            )

            PlayerTransportRow(
                isPlaying: true,
                onPrevious: {},
                onPlayPause: {},
                onNext: {}
            )

            if panel > 0 {
                PlayerToolRow(
                    orderMode: orderMode,
                    pressedIndex: panelPressed,
                    onOrder: {},
                    onQueue: {},
                    onAirPlay: {},
                    onDelete: {}
                )
                .frame(height: PlayerChromeLayout.rowHeight * panel)
                .padding(.top, PlayerChromeLayout.expandedTopPadding)
                .opacity(panel)
                .clipped()
            }
        }
    }

    /// 顺序键点按环（自动分镜用）：落在与命中表同一格上
    @ViewBuilder private var orderTapRing: some View {
        if orderTap > 0, let cell = DemoPlayerChrome.toolRowCells(panelOpen: true).first {
            Circle()
                .strokeBorder(accentColor.opacity(0.85 * orderTap), lineWidth: 1.2)
                .frame(width: PlayerChromeLayout.orderRingSide, height: PlayerChromeLayout.orderRingSide)
                .position(x: cell.midX, y: cell.midY)
        }
    }
}

// MARK: - 播放页命中表（真机 pt）

/// 播放页命中表：全部由 PlayerChromeLayout 与 393×852 画布派生，与画布内真组件同源。
/// 外壳（GuideDemoView / GuideDemoState）先把沙盒坐标过 DemoPhoneMetrics.canvasPoint 再查这里。
@MainActor
enum DemoPlayerChrome {
    /// 演示进度固定值（真机读 PlayerEngine）
    static let progressFraction: Double = 0.38
    /// 演示已播秒数（1:24）
    static let elapsed: TimeInterval = 84

    /// 曲目时长（"m:ss" → 秒）
    static func duration(of song: DemoSong) -> TimeInterval {
        let parts = song.duration.split(separator: ":")
        let minutes = parts.first.flatMap { TimeInterval($0) } ?? 0
        let seconds = parts.count > 1 ? (TimeInterval(parts[1]) ?? 0) : 0
        return minutes * 60 + seconds
    }

    /// 封面切歌命中区
    static var coverRect: CGRect {
        PlayerChromeLayout.coverRect(
            containerWidth: DemoPhoneMetrics.canvasWidth,
            topInset: DemoPhoneMetrics.safeAreaTop + PlayerChromeLayout.verticalPadding
        )
    }

    /// 上滑展开的起点区（底部一整片）
    static var controlZone: CGRect {
        CGRect(
            x: 0,
            y: DemoPhoneMetrics.canvasHeight - PlayerChromeLayout.controlZoneHeight,
            width: DemoPhoneMetrics.canvasWidth,
            height: PlayerChromeLayout.controlZoneHeight
        )
    }

    /// 小歌词窗命中带：标题块以下、控制区以上，取中间一段（与两段弹性间距的居中布局同源）
    static func miniLyricsBand(panelOpen: Bool) -> CGRect {
        let top = headerBottom
        let bottom = controlsTop(panelOpen: panelOpen)
        let height = min(PlayerChromeLayout.miniLyricsHeight, max(0, bottom - top))
        let inset = PlayerChromeLayout.horizontalInset(containerWidth: DemoPhoneMetrics.canvasWidth)
        return CGRect(
            x: inset,
            y: top + (bottom - top - height) / 2,
            width: DemoPhoneMetrics.canvasWidth - inset * 2,
            height: height
        )
    }

    /// 展开面板四键命中格（顺序 / 队列 / 隔空播放 / 删除）；面板收起时为空
    static func toolRowCells(panelOpen: Bool) -> [CGRect] {
        guard panelOpen else { return [] }
        let width = DemoPhoneMetrics.canvasWidth
        let inset = PlayerChromeLayout.horizontalInset(containerWidth: width)
        let rowX = inset + PlayerChromeLayout.rowPadding
        let rowWidth = width - inset * 2 - PlayerChromeLayout.rowPadding * 2
        let spacing = (rowWidth - PlayerChromeLayout.toolSide * 4) / 3
        let top = contentBottom - PlayerChromeLayout.rowHeight
        return (0 ..< 4).map { index in
            CGRect(
                x: rowX + CGFloat(index) * (PlayerChromeLayout.toolSide + spacing),
                y: top,
                width: PlayerChromeLayout.toolSide,
                height: PlayerChromeLayout.rowHeight
            )
        }
    }

    // MARK: 派生

    /// 内容区底边（Home 指示条 + 页内竖直内边距以上）
    private static var contentBottom: CGFloat {
        DemoPhoneMetrics.canvasHeight
            - DemoPhoneMetrics.homeIndicator
            - PlayerChromeLayout.verticalPadding
    }

    /// 标题块底边（封面区 + 间距 + 单行标题块）
    private static var headerBottom: CGFloat {
        DemoPhoneMetrics.safeAreaTop
            + PlayerChromeLayout.verticalPadding
            + PlayerChromeLayout.artworkSectionHeight(containerWidth: DemoPhoneMetrics.canvasWidth)
            + PlayerChromeLayout.headerSpacing
            + PlayerChromeLayout.titleBlockMinHeight
    }

    /// 控制区高度（进度/时间 + 三键 + 可选展开行）
    static func controlsHeight(panelOpen: Bool) -> CGFloat {
        let transportHeight = PlayerChromeLayout.rowHeight + PlayerChromeLayout.rowPadding * 2
        let expanded = panelOpen
            ? PlayerChromeLayout.controlStackSpacing
            + PlayerChromeLayout.expandedTopPadding
            + PlayerChromeLayout.rowHeight
            : 0
        return PlayerChromeLayout.progressSectionMinHeight
            + PlayerChromeLayout.controlStackSpacing
            + transportHeight
            + expanded
    }

    /// 控制区顶边
    static func controlsTop(panelOpen: Bool) -> CGFloat {
        contentBottom - controlsHeight(panelOpen: panelOpen)
    }
}

// MARK: - 全屏歌词页

/// 全屏歌词：393×852 画布 + 真机歌词行（LyricsLinesDisplay），中间行逐字点亮。
/// progress 1 = 整行点亮；plain 把逐字色退回普通歌词色（退出跟唱）。
/// 与真机 LyricsView 的区别只在「不滚动、不自动跟随、无手势」——算法全留在真机壳。
struct DemoPhoneLyrics: View {
    let song: DemoSong
    var progress: Double = 1
    var plain: Double = 0

    private var displayLines: [LyricsLine] {
        DemoKaraokeLyrics.lines(song.lyricLines)
    }

    var body: some View {
        DemoPhoneCanvas {
            ZStack {
                // 与真机 LyricsView（封面毛玻璃·深色）同款：模糊封面已由宿主铺底
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(DemoKaraokeChrome.pageScrimOpacity)

                ZStack {
                    LyricsLinesDisplay(
                        lines: displayLines,
                        activeIndex: 2,
                        time: progress * DemoKaraokeLyrics.lineDuration
                    )
                    .opacity(1 - plain)

                    LyricsLinesDisplay(
                        lines: displayLines,
                        activeIndex: 2,
                        karaokeOn: false,
                        time: progress * DemoKaraokeLyrics.lineDuration
                    )
                    .opacity(plain)
                }
                .frame(
                    width: DemoPhoneMetrics.canvasWidth,
                    height: DemoKaraokeChrome.lyricRowHeight * CGFloat(DemoKaraokeChrome.lyricRowCount)
                )
                .position(
                    x: DemoPhoneMetrics.canvasWidth / 2,
                    y: DemoPhoneMetrics.canvasHeight * 0.48
                )
            }
        }
        // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoState）
        .allowsHitTesting(false)
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - 歌词搜索页

/// 搜索页：真机 LyricsSearchContent（标题栏 / 双输入框 / 结果行），只喂 demo 候选。
/// typed 驱动输入框逐字出现；appear 逐条放出行数（与真机结果列表同一份行渲染）。
struct DemoPhoneSearch: View {
    let song: DemoSong
    let typed: Int
    let appear: Double
    let accentColor: Color

    private var query: String {
        String(song.lyrics[2].prefix(typed))
    }

    private var candidates: [LyricsSearchCandidate] {
        let songs = DemoSong.all
        let start = songs.firstIndex { $0.id == song.id } ?? 0
        return (0 ..< 3).map { offset in
            let candidate = songs[(start + 1 + offset) % songs.count]
            return LyricsSearchCandidate(
                source: offset == 1 ? .netease : .lrclib,
                title: candidate.title,
                artist: candidate.artist,
                duration: nil,
                text: candidate.lyricLines.joined(separator: "\n"),
                tlyric: offset == 1 ? "" : nil
            )
        }
    }

    private var visibleCount: Int {
        min(candidates.count, max(0, Int(appear * 3.4)))
    }

    var body: some View {
        DemoPhoneCanvas {
            ZStack(alignment: .top) {
                // 真机搜索页与歌词页同底：封面毛玻璃（模糊封面由宿主铺）+ 雾面压暗
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(DemoKaraokeChrome.pageScrimOpacity)

                LyricsSearchContent(
                    trackTitle: song.title,
                    searchTitle: .constant(query),
                    searchArtist: .constant(song.artist),
                    searching: false,
                    searched: appear > 0,
                    searchError: "",
                    results: Array(candidates.prefix(visibleCount)),
                    applyingIndex: nil,
                    manualActive: false,
                    manualIsGenerated: false,
                    highlightedIndex: appear > 0.5 ? 1 : nil,
                    onClose: {},
                    onSearch: {},
                    onCreateLyrics: nil,
                    onApply: { _, _ in }
                )
                .padding(.top, DemoPhoneMetrics.safeAreaTop)
                .padding(.bottom, DemoPhoneMetrics.homeIndicator)
            }
        }
        // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoState）
        .allowsHitTesting(false)
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .dark)
        .environment(\.appAccentColor, accentColor)
    }
}

// MARK: - 点按指示

/// 手指点按：白色实心点 + 两段式扩散环（内环先扩、外环随后淡出）
struct DemoFinger: View {
    /// 0…1 点按进度（>0 才出现扩散环）
    let tap: Double

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(.white.opacity(0.75 * (1 - tap)), lineWidth: 1.5)
                .frame(width: 16 + 16 * CGFloat(tap), height: 16 + 16 * CGFloat(tap))
            Circle()
                .strokeBorder(.white.opacity(0.5 * (1 - tap)), lineWidth: 1)
                .frame(width: 12 + 34 * CGFloat(tap), height: 12 + 34 * CGFloat(tap))
                .opacity(tap > 0.05 ? 1 : 0)
            Circle()
                .fill(.white.opacity(0.95))
                .frame(width: 9, height: 9)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
        }
    }
}
