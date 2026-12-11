//
//  PlayerContentComponents.swift
//  TingFi
//
// target: ios-only（播放页展示层：真机 PlayerView 与帮助页演示共用；Mac 侧是 MacPlayerView）
//
//  2026-12-11 从 PlayerView / PlayerView+Artwork / PlayerView+TitleAndLyrics / PlayerOverlays
//  抽出「长什么样」：封面块、标题/歌手 + 右侧三键、封面下小歌词窗。真机侧只剩取数与交互，
//  演示侧（GuideDemoPlayer）按 393×852 画布直接调同一份组件 —— 真机改版式，演示自动跟随。
//
//  几何纪律：本文件的尺寸全部是**真机 pt**，集中在 PlayerChromeLayout；
//  视图排版与演示的命中表都从这一份取数，禁止在演示侧再写一套缩放后的魔数。
//  组件不读 PlayerEngine / AppServices：只接参数与空实现闭包（演示侧传空实现）。
//

import SwiftUI

// MARK: - 播放页几何（真机 pt）

/// 播放页的几何与字号档位：真机 PlayerView 排版与帮助页演示共用。
///
/// 只放「真机数字」；圆角 / 间距落在 DesignTokens 的仍走 DesignTokens（本文件不重复定义）。
@MainActor
enum PlayerChromeLayout {
    // MARK: 页边距与区块间距

    /// 播放页竖直内边距（真机 `.padding(.vertical)`）
    static let verticalPadding: CGFloat = 16
    /// 封面区 → 标题区的间距（真机内层 VStack spacing：常规 24，紧凑档 20）
    static var headerSpacing: CGFloat { usesCompactFonts ? 20 : 24 }
    /// 进度 / 三键 / 展开区之间的间距（真机控制 VStack spacing：常规 16，紧凑档 12）
    static var controlStackSpacing: CGFloat { usesCompactFonts ? 12 : 16 }
    /// 封面区与小歌词窗之间的弹性间距下限（真机 16/20）
    static var minSpacer: CGFloat { usesCompactFonts ? 16 : 20 }

    // MARK: 封面

    /// 封面最大边长
    static let artworkMaxSide: CGFloat = 360
    /// 封面区左右留白（宽度 - 40）
    static let artworkSideBleed: CGFloat = 40
    /// 封面区高度预留（屏幕宽 - 80）
    static let artworkReservedHeight: CGFloat = 80

    // MARK: 控制区

    /// 上一首 / 下一首命中格（56×56）
    static let transportSide: CGFloat = 56
    /// 播放暂停命中格（72×72）
    static let playSide: CGFloat = 72
    /// 展开工具行单键命中格（56×56）
    static let toolSide: CGFloat = 56
    /// 三键行 / 工具行内容高度（= 播放键 72；外层另加 rowPadding）
    static let rowHeight: CGFloat = 72
    /// 行内边距（上下左右各 8）
    static let rowPadding: CGFloat = 8
    /// 展开区顶部内边距（让工具行比三键行再低 2pt）
    static let expandedTopPadding: CGFloat = 2
    /// 进度条外层高度（真机 1pt；条本身 4pt，溢出由上层布局自然容纳）
    static let progressBarHeight: CGFloat = 1
    /// 进度条底轨 / 已播条高度
    static let progressTrackHeight: CGFloat = 4
    /// 进度条圆形把手直径
    static let progressThumb: CGFloat = 12
    /// 进度条 + 时间行的最小高度（演示命中估算用：1 + 16 + 时间行）
    static let progressSectionMinHeight: CGFloat = 33
    /// 顺序键点按环直径（演示分镜用）
    static let orderRingSide: CGFloat = 42
    /// 下拉 / 上滑手势的控制区高度（演示命中用：底部 280pt 起手即算控制区）
    static let controlZoneHeight: CGFloat = 280

    // MARK: 演示命中估算（渲染走自然排版，这两项只用于把命中带框住）

    /// 单行标题块的最小高度（标题 .title2 + 歌手 .subheadline + 4 间距）
    static let titleBlockMinHeight: CGFloat = 46
    /// 小歌词窗高度（三行 74 + 上下各 12）
    static let miniLyricsHeight: CGFloat = 98

    // MARK: 字号档位

    /// 真机沿用「非标准缩放屏收一档字号」的既有判定（Display Zoom / 2x 机型）
    static var usesCompactFonts: Bool {
        UIScreen.main.scale < UIScreen.main.nativeScale
    }

    /// 标题
    static var titleFont: Font { usesCompactFonts ? .title3 : .title2 }
    /// 歌手
    static var artistFont: Font { usesCompactFonts ? .caption : .subheadline }
    /// 标题右侧三键（收藏 / 对齐 / 入歌单）
    static var actionFont: Font { usesCompactFonts ? .title3 : .title2 }
    /// 标题右侧三键的水平间距
    static var actionSpacing: CGFloat { usesCompactFonts ? 16 : 20 }
    /// 上一首 / 下一首
    static var transportFont: Font { usesCompactFonts ? .title2 : .title }
    /// 播放暂停
    static var playFont: Font { usesCompactFonts ? .title : .largeTitle }
    /// 工具行（队列 / 隔空播放 / 删除 / 定时）
    static var toolFont: Font { usesCompactFonts ? .title2 : .title }

    // MARK: 宽度派生（真机把实际宽度传进来，演示传 393 画布宽）

    /// 播放页左右内边距：自适应夹取（5% 宽度，夹在 16…20）
    static func horizontalInset(containerWidth: CGFloat) -> CGFloat {
        max(16, min(20, containerWidth * 0.05))
    }

    /// 封面区高度（真机：屏幕宽 - 80，最多 360）
    static func artworkSectionHeight(containerWidth: CGFloat) -> CGFloat {
        min(artworkMaxSide, containerWidth - artworkReservedHeight)
    }

    /// 封面边长（真机：内容宽 - 40 与 360 取小，再被封面区高度夹住）
    static func artworkSide(containerWidth: CGFloat) -> CGFloat {
        let inset = horizontalInset(containerWidth: containerWidth)
        let innerWidth = containerWidth - inset * 2
        let maxWidth = min(innerWidth - artworkSideBleed, artworkMaxSide)
        return min(maxWidth, artworkSectionHeight(containerWidth: containerWidth))
    }

    /// 封面命中矩形（真机 pt）：封面区顶部锚定、水平居中
    static func coverRect(containerWidth: CGFloat, topInset: CGFloat) -> CGRect {
        let inset = horizontalInset(containerWidth: containerWidth)
        let innerWidth = containerWidth - inset * 2
        let side = artworkSide(containerWidth: containerWidth)
        return CGRect(
            x: inset + (innerWidth - side) / 2,
            y: topInset,
            width: side,
            height: side
        )
    }
}

// MARK: - 封面块

/// 封面块：灰底圆角 12 + 内容（真机送 Image(uiImage:)，演示送 DemoCoverArt）。
/// 尺寸与裁切由本组件统一给，闭包只负责内容 —— 真机/演示不会各裁各的。
struct PlayerArtworkTile<Artwork: View>: View {
    let size: CGFloat
    private let artwork: () -> Artwork

    init(size: CGFloat, @ViewBuilder artwork: @escaping () -> Artwork) {
        self.size = size
        self.artwork = artwork
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(Color.gray.opacity(0.1))
                .frame(width: size, height: size)

            artwork()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))
        }
    }
}

/// 无封面时的兜底图标（灰底圆角由 PlayerArtworkTile 给）
struct PlayerArtworkMissingIcon: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "music.note")
            .font(.system(size: min(80, size * 0.2)))
            .foregroundColor(.secondary)
    }
}

// MARK: - 标题 / 歌手 / 右侧三键

/// 标题块：左标题与歌手（可点：真机跳专辑 / 艺术家；无元数据时是纯文本），
/// 右侧收藏 / 歌词对齐 / 入歌单三键。
/// 演示侧传空实现闭包：画布整体不接收点按，按钮只是版式。
struct PlayerTitleBlock: View {
    let title: String
    var artist: String?
    var isFavorite: Bool = false
    var isAligned: Bool = false
    var canAlign: Bool = true
    var onTitleTap: (() -> Void)?
    var onArtistTap: (() -> Void)?
    let onLike: () -> Void
    let onAlign: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: DesignTokens.space16) {
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                titleView
                artistView
            }

            Spacer()

            HStack(spacing: PlayerChromeLayout.actionSpacing) {
                likeButton
                alignButton
                addButton
            }
        }
        .padding(.horizontal, DesignTokens.space8)
    }

    // MARK: 标题与歌手

    @ViewBuilder private var titleView: some View {
        if let onTitleTap {
            Button(action: onTitleTap) {
                titleText.foregroundColor(.primary)
            }
            .buttonStyle(PlainButtonStyle())
        } else {
            titleText
        }
    }

    private var titleText: some View {
        Text(title)
            .font(PlayerChromeLayout.titleFont)
            .fontWeight(.semibold)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder private var artistView: some View {
        if let artist {
            if let onArtistTap {
                Button(action: onArtistTap) {
                    artistText(artist)
                }
                .buttonStyle(PlainButtonStyle())
            } else {
                artistText(artist)
            }
        }
    }

    private func artistText(_ name: String) -> some View {
        Text(name)
            .font(PlayerChromeLayout.artistFont)
            .foregroundColor(.secondary)
            .lineLimit(1)
    }

    // MARK: 右侧三键

    private var likeButton: some View {
        Button(action: onLike) {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(PlayerChromeLayout.actionFont)
                .foregroundColor(isFavorite ? .red : .primary)
        }
    }

    /// 歌词时间轴对齐入口：无同步歌词 / 不可对齐时灰显；已对齐过换带勾图标
    private var alignButton: some View {
        Button(action: onAlign) {
            Image(systemName: isAligned ? "waveform.badge.checkmark" : "waveform.badge.magnifyingglass")
                .font(PlayerChromeLayout.actionFont)
                .foregroundColor(canAlign ? .primary : .secondary)
        }
        .accessibilityLabel(isAligned ? "lyrics.align.action.realign".localized : "lyrics.align.action".localized)
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Image(systemName: "plus.circle")
                .font(PlayerChromeLayout.actionFont)
                .foregroundColor(.primary)
        }
    }
}

// MARK: - 小歌词窗

/// 封面下的小歌词窗：三行（上一句 / 当前句 / 下一句），当前句放大 + 主题色。
/// 真机由 LyricMiniSection 求 activeIndex 后传三行文本；演示直接传 demo 歌词。
struct PlayerMiniLyricsContent: View {
    var previous: String?
    var current: String?
    var next: String?
    /// 是否有时间轴歌词（false 时走「纯文本首行 / 无歌词」分支）
    var hasSyncedLines = true
    /// 无时间轴歌词时的首行
    var plainFallback: String?
    var isLoading = false
    /// 当前句下标：只作为切换动画的 value（真机传 activeIndex，演示传固定值）
    var activeIndex: Int?
    /// App 强调色（读环境值；根注入见 ContentView / 演示画布根）
    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        Group {
            if isLoading {
                Text("lyrics_mini_loading".localized)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            } else if hasSyncedLines {
                VStack(spacing: DesignTokens.space6) {
                    miniLine(previous, isActive: false)
                    miniLine(current, isActive: true)
                    miniLine(next, isActive: false)
                }
                .frame(maxWidth: .infinity)
            } else if let plainFallback {
                // 无时间轴歌词：显示第一行
                Text(DisplayScriptNormalizer.display(plainFallback))
                    .font(.callout.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            } else {
                Text("lyrics_mini_none".localized)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, DesignTokens.space12)
        .padding(.horizontal, DesignTokens.space16)
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.2), value: activeIndex)
    }

    private func miniLine(_ text: String?, isActive: Bool) -> some View {
        Text(text ?? "")
            .font(isActive ? .body.weight(.semibold) : .subheadline)
            .foregroundColor(isActive ? accentColor : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}
