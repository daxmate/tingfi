//
//  MacLibraryView+Layout.swift
//  TingFi
//
//  MacLibraryView 的「版式」分片（TingFiMac target only，2026-12-01）。
//
//  为什么单独一个文件：StructuralBudgetContractTests 的单文件 600 行预算 ——
//  MacLibraryView.swift 保留主结构（body / 玻璃 / 工具栏 / sheet），这里只放
//  「两种版式怎么搭」（默认三栏 / 底部条两栏）。
//
//  分片约定（照抄 +Data / +Sidebar / +Content / +SyncPanel）：body 要引用的成员
//  一律 internal（不能 private），跨文件可见。
//

import SwiftUI

extension MacLibraryView {
    /// NavigationSplitView 的可见性绑定：真相源在 MacViewMenuState（菜单与视图共用一份）
    /// 分片：跨文件可见（原 private）
    var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { viewMenuState.columnVisibility },
            set: { viewMenuState.columnVisibility = $0 }
        )
    }

    /// 主窗版式：两种模式只切换分栏子树，玻璃 / 工具栏 / sheet / 通知等修饰器都留在外层
    /// 共用链上；@State 全在 MacLibraryView 上 —— 切模式不会丢列表选中（滚动位置由列表
    /// 内部维护，分栏子树重建时会回到顶部）。
    /// 分片：跨文件可见（原 private）
    var splitLayout: some View {
        Group {
            if viewMenuState.isPlayerBarVisible {
                playerBarLayout
            } else {
                threeColumnLayout
            }
        }
        // 列分隔线隐藏（暗色下 AppKit 在玻璃上画纯黑 1pt 线，见 MacSplitDividerNormalizer）：
        // 挂在两种版式共用的这层，三栏与底部条都生效；只改绘制（alpha=0）、不动栏宽与拖动。
        .background(MacSplitDividerNormalizer())
    }

    /// 默认版式（改版前）：三栏 —— 侧栏 + 列表 + 右栏播放区（上控制、下歌词）。
    /// 分片：跨文件可见（原 private）
    var threeColumnLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } content: {
            contentColumn
                // 玻璃生效时补一条表线同款的 1pt 细线：AppKit 的黑线已被 alpha 置 0
                // （MacSplitDividerNormalizer），可见细线交给 SwiftUI 画，不依赖挂载时机。
                .overlay(alignment: .trailing) { macColumnHairline }
                // 三栏时 detail（播放区）吸收多余宽度，内容列保留 600 上限。
                // min 提到 420：macOS 27.0 起覆盖式侧栏把侧栏宽算进内容列 pane（SwiftUI 用
                // contentInsets.left 垫出侧栏宽后再摆内容）：min 320 时 pane 530 − 侧栏 210 = 320，
                // 列表 6 列挤不下 → 横向溢出可滚动 → 可被拖进透明侧栏底下（穿透）。
                // 与 ideal 对齐后可见宽稳定 420，配合 MacTrackColumnResizer 的列宽收敛不溢出。
                .navigationSplitViewColumnWidth(min: 420, ideal: 420, max: 600)
        } detail: {
            // 只建薄壳，不在这里读 playbackTime（4Hz 订阅见 MacPlayerDetailHost）。
            MacPlayerDetailHost(
                player: player,
                artistName: currentArtistName,
                onPlayPause: togglePlayPause,
                onNext: { Task { await player.nextTrack(autoplay: true) } },
                onPrevious: { Task { await player.previousTrack(autoplay: true) } },
                onSeek: { time in
                    Task { await player.seek(to: time) }
                }
            )
        }
    }

    /// 底部条版式：两栏 —— 侧栏 + 列表（吃满剩余宽度）+ 底部 MacPlayerBar；
    /// 右栏让给列表，歌词改由主窗内覆盖层提供。
    /// 分片：跨文件可见（原 private）
    var playerBarLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            contentColumn
                // 两栏时内容列是唯一弹性列：不给上限，否则整组被卡在 ~880 并居中，
                // 两侧露出窗口背景（玻璃背景跟随分栏尺寸 → 透明边）。
                .navigationSplitViewColumnWidth(min: 320, ideal: 700)
        }
        // 播放条挂整窗 safeAreaInset（不是某一栏），列表/网格自动给它让出高度。
        .safeAreaInset(edge: .bottom, spacing: DesignTokens.space0) {
            MacPlayerBar(
                artistName: currentArtistName,
                isGlassActive: isWindowGlassActive,
                onShowLyrics: { isLyricsOverlayPresented = true },
                onShowPlayerPanel: { viewMenuState.showPlayerPanel() }
            )
        }
        // 歌词覆盖层：主窗内浮层（只叠加图层，不重建分栏，列表选中/滚动不受影响）
        .overlay {
            if isLyricsOverlayPresented {
                MacLyricsOverlay(artistName: currentArtistName) {
                    isLyricsOverlayPresented = false
                }
            }
        }
    }

    /// 两种版式共用的内容列（列表 / 网格）：玻璃底与交替行底色口径一致。
    /// 分片：跨文件可见（原 private）
    var contentColumn: some View {
        contentList
            .scrollContentBackground(isWindowGlassActive ? .hidden : .automatic)
            .alternatingRowBackgrounds(isWindowGlassActive ? .disabled : .automatic)
            // 覆盖式侧栏（全屏等）下内容列 pane 从 x=0 铺在侧栏下面 → 让出侧栏宽度，
            // 列表不再从透明侧栏下透出；非覆盖态 / 侧栏折叠 / 玻璃关闭时 inset=0，行为不变。
            .padding(.leading, sidebarOverlayInset)
            .background {
                MacSidebarOverlayInsetProbe { inset in sidebarOverlayInset = inset }
                    .allowsHitTesting(false)
            }
    }

    /// 三栏版式内容列右侧的 1pt 细线：只在玻璃生效时画（非玻璃模式系统自带分隔线正常）。
    @ViewBuilder
    var macColumnHairline: some View {
        if isWindowGlassActive {
            MacColumnHairline()
        }
    }
}

/// 列分隔细线：View 扩展方法拿不到 @Environment(\.colorScheme)，按既有惯例包一层 mini View。
/// 规格与曲目表行分隔线一致：1pt、暗色外观白 10% / 亮色外观黑 10%；offset 0.5 让右边缘
/// 正好压在列边界上（实测 pane 边界 x=638.5，内容列 trailing=638）。
private struct MacColumnHairline: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
            .frame(width: 1)
            .offset(x: 0.5)
            .allowsHitTesting(false)
    }
}

// MARK: - 右栏播放区薄壳

/// 三栏版式右栏的播放页薄壳（2026-12-06 播放期内存优化）。
///
/// 为什么需要这层壳：PlaybackProgress 是独立 @Observable（PlayerEngine.progress 标了
/// @ObservationIgnored），playbackTime 每 0.25s 变一次。原先
/// MacLibraryView.threeColumnLayout 直接在 body 里读 player.progress.playbackTime
/// ⇒ **整个 NavigationSplitView（侧栏 + 列表 + 详情）每 0.25s 重算一次 body**，
/// 播放中堆里堆积 PropertyList.Element / AnyTrackedValue（实测 2.3MB + 2.7MB 量级）。
/// 读取下推到本壳后，4Hz 失效只波及本壳与内部 MacPlayerView，侧栏/列表不参与。
///
/// 口径：视觉与交互零变化 —— 内部仍是原 MacPlayerView，参数逐项原样传；
/// 本文件只多一层 SwiftUI 视图值，不新增状态、不改布局。
struct MacPlayerDetailHost: View {
    /// 播放引擎引用（可观察；本壳 body 读 progress.playbackTime 才建立订阅）
    let player: PlayerEngine
    let artistName: String?
    let onPlayPause: () -> Void
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        MacPlayerView(
            track: player.currentTrack,
            artistName: artistName,
            isPlaying: player.isPlaying,
            duration: player.duration,
            playbackTime: player.progress.playbackTime,
            onPlayPause: onPlayPause,
            onNext: onNext,
            onPrevious: onPrevious,
            onSeek: onSeek
        )
    }
}
