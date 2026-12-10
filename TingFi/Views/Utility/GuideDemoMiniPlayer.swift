//
//  GuideDemoMiniPlayer.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示：收起播放页后露出的媒体库首页 + 底部迷你播放条）
//
//  用户 2026-12-10 拍板换方案：演示不再手绘复刻 App 界面，而是**复用真实组件**。
//  做法：内容按真机 393×852 排版（DemoPhoneCanvas），整体缩放 0.51 塞进 200×434 卡片。
//    · 首页标题行    ← LibraryHomeHeaderView（真机同一份）
//    · 首页分区行    ← LibrarySectionRowView（真机同一份）
//    · 底部迷你条    ← MiniPlayerBarContent（真机 MiniPlayerView 的展示层，同一份）
//  演示侧只提供 demo 数据（Localized / DemoSong），不注入 PlayerEngine，也不参与点按：
//  点按仍由外壳 DragGesture → GuideDemoState 按坐标判定（画布整体 allowsHitTesting(false)）。
//  几何只留命中区 DemoMiniPlayerMetrics.barRect，与画布内真组件同一份真机数字派生。
//

import SwiftUI

// MARK: - 画布

/// 真机画布：内容按 393×852（iPhone 15 逻辑点）排版，再整体缩放到 200×434 沙盒。
/// 以后所有演示都用它，别再手写缩放后的尺寸 —— 写「真机 pt」，缩放交给这里。
struct DemoPhoneCanvas<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(width: DemoPhoneMetrics.canvasWidth, height: DemoPhoneMetrics.canvasHeight)
            .scaleEffect(DemoPhoneMetrics.canvasScale, anchor: .topLeading)
            .frame(
                width: DemoPhoneMetrics.width,
                height: DemoPhoneMetrics.height,
                alignment: .topLeading
            )
            .clipped()
    }
}

// MARK: - 几何

/// 迷你播放条命中区（沙盒坐标）。数值全部由画布内真组件的同一份真机几何派生：
/// 左右 12、高 84（封面 60 + 上下各 12）、底边距 = Home 指示条 34。
enum DemoMiniPlayerMetrics {
    /// 整条命中区（GuideDemoState.tapPlayer 用它判「点到了迷你条」；与视图同一份几何）
    static var barRect: CGRect {
        CGRect(
            x: DemoPhoneMetrics.s(DemoPhoneMetrics.miniBarSideInset),
            y: DemoPhoneMetrics.height
                - DemoPhoneMetrics.s(DemoPhoneMetrics.homeIndicator)
                - DemoPhoneMetrics.s(DemoPhoneMetrics.miniBarHeight),
            width: DemoPhoneMetrics.width - DemoPhoneMetrics.s(DemoPhoneMetrics.miniBarSideInset) * 2,
            height: DemoPhoneMetrics.s(DemoPhoneMetrics.miniBarHeight)
        )
    }
}

// MARK: - 媒体库首页

/// 播放页底下露出的媒体库首页：标题行 + 4 个分区行 + 底部悬浮迷你条。
/// 全部是真机组件（LibraryHomeHeaderView / LibrarySectionRowView / MiniPlayerBarContent），
/// 整页随收起进度淡入并轻微上浮。
struct DemoLibraryHome: View {
    /// 0…1 播放页收起进度（0 = 被播放页完全盖住）
    let dismiss: Double
    let accentColor: Color

    private var progress: Double { min(1, max(0, dismiss)) }

    var body: some View {
        DemoPhoneCanvas {
            ZStack(alignment: .bottom) {
                // 跟随深浅色（真机首页底色），不再是演示专用的粉色背景
                Color(.systemBackground)

                ScrollView {
                    VStack(spacing: LibraryHomeLayout.rowSpacing) {
                        LibraryHomeHeaderView(
                            isConnecting: false,
                            isConnected: false,
                            onSearch: {},
                            onStats: {},
                            onSettings: {}
                        )

                        // 首页默认顺序：所有歌曲 → 我喜欢的音乐 → 播放列表 → 艺术家
                        LibrarySectionRowView(
                            title: Localized.allSongs,
                            subtitle: Localized.songsCountOnly(42),
                            icon: "music.note",
                            color: accentColor
                        )
                        LibrarySectionRowView(
                            title: Localized.likedSongs,
                            subtitle: Localized.yourFavorites,
                            icon: "heart.fill",
                            color: .red
                        )
                        LibrarySectionRowView(
                            title: Localized.playlists,
                            subtitle: Localized.yourPlaylists,
                            icon: "music.note.list",
                            color: .green
                        )
                        LibrarySectionRowView(
                            title: Localized.artists,
                            subtitle: Localized.browseByArtist,
                            icon: "person.2.fill",
                            color: .purple
                        )
                    }
                    .padding(LibraryHomeLayout.contentPadding)
                    .padding(.bottom, LibraryHomeLayout.bottomPadding)
                }
                // 状态栏 / 灵动岛让位（真机 59）
                .padding(.top, DemoPhoneMetrics.safeAreaTop)

                // 迷你条：随收起进度从底边升起（画布内一律真机 pt，不再套 s()）
                MiniPlayerBarContent(
                    title: demoSong.title,
                    artist: demoSong.artist,
                    isPlaying: true,
                    progressFraction: 0.38,
                    artwork: {
                        DemoCoverArt(song: demoSong, showsCaption: false)
                    },
                    onPrevious: {},
                    onPlayPause: {},
                    onNext: {}
                )
                // 水平不再加边距：MiniPlayerBarContent 自带真机 12（真机靠 safeAreaInset 全宽摆放）
                .padding(.bottom, DemoPhoneMetrics.homeIndicator)
                .offset(
                    y: CGFloat(1 - progress)
                        * (DemoPhoneMetrics.miniBarHeight + DemoPhoneMetrics.homeIndicator)
                )
                .opacity(progress)
            }
        }
        // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoState）
        .allowsHitTesting(false)
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
        .opacity(progress)
        .offset(y: CGFloat(1 - progress) * DemoPhoneMetrics.s(16))
    }

    /// 演示曲目（迷你条标题/艺人/封面）。
    private var demoSong: DemoSong { DemoSong.all[0] }
}
