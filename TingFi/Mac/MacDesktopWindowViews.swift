//
//  MacDesktopWindowViews.swift
//  TingFi
//
//  桌面浮窗内容视图（E3→v2；TingFiMac target only）：
//  - MacMiniPlayerView：迷你播放器薄壳（web mini.html 语义；卡片实现在 MacMiniPlayerCard，与菜单栏面板共用）——点封面/标题 = 返回主窗（v2：迷你模式与主窗互斥，封面是唯一显式出口）
//  - MacDesktopLyricView：桌面歌词（web desktop-lyric.html 语义）——当前句大字 + 译文行（跟随「歌词」分类译文偏好），字号读 DeleteSettings.desktopLyricFontSize；
//    当前句有逐字时间时走共享 `LyricKaraokeText` 逐字填充（与播放页同一组件 / 同一条时间轴），无歌词/无播放时占位不打扰
//
//  两视图都由 DesktopWindowsManager 置于透明无边框置顶 NSPanel 中；数据源：PlayerEngine.shared + KaraokeController.shared（主窗播放时注入歌词）。
//  桌面歌词仅存在于迷你模式（主窗态歌词在窗内面板，不产生桌面歌词）；显隐收敛见 MacDesktopWindowsManager。
//

import Combine
import SwiftUI

// MARK: - 迷你播放器窗

struct MacMiniPlayerView: View {
    /// 浮窗管理器：仅用于「点封面 / 标题返回主窗」这一宿主动作（卡片内部不直连）
    @Environment(DesktopWindowsManager.self) private var desktopWindows

    var body: some View {
        // 卡片与菜单栏面板共用同一份实现；浮窗形态 = 可拖整窗 + 桌面歌词按钮。
        MacMiniPlayerCard(placement: .desktopWindow, onOpenMainWindow: { desktopWindows.showMainWindow() })
    }
}

// MARK: - 桌面歌词窗

struct MacDesktopLyricView: View {
    @Environment(KaraokeController.self) private var karaoke
    @Environment(PlayerEngine.self) private var player
    /// 逐字填充色与播放页同一强调色（浮窗装配点 = MacDesktopWindowsManager 的 AccentInjector）
    @Environment(\.appAccentColor) private var appAccentColor
    /// 字号（设置页改动经 tingfiSettingsDidChange 刷新）
    @State private var fontSize: Double = DeleteSettings.load().desktopLyricFontSize
    @State private var showTranslation = DeleteSettings.load().lyricShowTranslation
    @State private var showRoman = DeleteSettings.load().lyricShowRoman
    @State private var lyricOffset: Double = DeleteSettings.load().lyricOffset
    /// 当前高亮行 + 5Hz 采样源：仅在索引变化时写 @State → 句子不变不重建歌词树
    @State private var activeIndex: Int?
    private let tick = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    /// 逐字刷新节拍上限（15Hz）：只给「播放中 + 当前行有逐字时间」的主行；
    /// 暂停 / 无逐字数据时不建 TimelineView，刷新回到上面 0.2s 的切句定时器（控功耗）。
    private static let karaokeMinimumInterval: TimeInterval = 1.0 / 15.0

    /// 主行字号字重（逐字 / 整行走同一个字体，保证两条路径版式完全一致）
    private var lineFont: Font {
        CachedFont.system(size: fontSize, weight: .semibold)
    }

    var body: some View {
        content(line: currentLine)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, DesignTokens.space24)
            .padding(.vertical, DesignTokens.space12)
            .onReceive(tick) { _ in refreshActiveLine() }
            .onAppear { refreshActiveLine() }
            .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
                let settings = DeleteSettings.load()
                fontSize = settings.desktopLyricFontSize
                showTranslation = settings.lyricShowTranslation
                showRoman = settings.lyricShowRoman
                lyricOffset = settings.lyricOffset
            }
            // 整窗拖动（隐式背景拖动在新系统上实测失效，见 macWindowDragGesture）
            .macWindowDragGesture()
    }

    /// 高亮行（切歌瞬间行数组可能先变、索引下一拍才重算 → 越界保护）
    private var currentLine: LyricsLine? {
        guard let activeIndex, karaoke.currentLines.indices.contains(activeIndex) else { return nil }
        return karaoke.currentLines[activeIndex]
    }

    private func refreshActiveLine() {
        let index = LyricTiming.activeLineIndex(time: player.playbackTime - lyricOffset, in: karaoke.currentLines)
        if index != activeIndex { activeIndex = index }
    }

    @ViewBuilder
    private func content(line: LyricsLine?) -> some View {
        VStack(spacing: DesignTokens.space6) {
            if let line {
                mainLine(line)
                if showRoman, let roman = line.displayRoman, !roman.isEmpty {
                    Text(roman)
                        .font(CachedFont.system(size: fontSize * 0.45, weight: .regular))
                        .foregroundColor(.white.opacity(0.72))
                        .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.6)
                }
                if showTranslation, let translation = line.displayTranslation, !translation.isEmpty {
                    Text(translation)
                        .font(CachedFont.system(size: fontSize * 0.55, weight: .regular))
                        .foregroundColor(.white.opacity(0.8))
                        .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.6)
                }
            } else {
                // 无歌词/前奏无句：弱占位，不打扰
                Text("♪")
                    .font(CachedFont.system(size: fontSize * 0.7))
                    .foregroundColor(.white.opacity(0.12))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 当前句主行。
    ///
    /// - 有逐字时间（自动对齐产物）→ 共享 `LyricKaraokeText`：时间轴与行级高亮同一条
    ///   （`playbackTime − lyricOffset`，不另算偏移），填充色与播放页 / Mac 歌词页一致。
    /// - 无逐字时间（绝大多数旧歌词）→ 普通整行白字，视觉与改前完全一致。
    /// - 高频刷新只挂在这一支：`TimelineView(.animation)` 上限 15Hz，暂停即 `paused`；
    ///   无逐字数据时根本不建 TimelineView（切句仍由 0.2s 定时器驱动）。
    @ViewBuilder
    private func mainLine(_ line: LyricsLine) -> some View {
        Group {
            if let timings = line.charTimings, !timings.isEmpty {
                TimelineView(
                    .animation(minimumInterval: Self.karaokeMinimumInterval, paused: !player.isPlaying)
                ) { _ in
                    LyricKaraokeText(
                        text: line.displayText,
                        timings: timings,
                        time: player.playbackTime - lyricOffset,
                        font: lineFont,
                        baseColor: appAccentColor.opacity(LyricKaraokeText.unfilledOpacity),
                        accentColor: appAccentColor
                    )
                }
            } else {
                Text(line.displayText)
                    .foregroundColor(.white)
            }
        }
        .font(lineFont)
        .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.6)
    }
}

// MARK: - 浮窗整窗拖动

extension View {
    /// 给无边框 `NSPanel` 的内容根加上「拖整窗」能力。
    ///
    /// 迷你播放窗 / 桌面歌词窗原本只靠 `isMovableByWindowBackground = true`
    /// 这条 AppKit 隐式背景拖动机制；实测在 macOS 27.2.1（xmini）上两个浮窗
    /// 完全拖不动，同一 App 在 macOS 27.0.1（xhome）上正常 —— 隐式机制在新系统上
    /// 不可靠，所以在内容根显式叠加 SwiftUI 原生 `WindowDragGesture`。
    ///
    /// - 用普通 `.gesture` 而不是 `highPriorityGesture`：子控件（封面返回主窗、
    ///   上一首/播放/下一首）的手势优先，按钮照旧可点。
    /// - deployment target 是 macOS 14.0，`WindowDragGesture` 只有 macOS 15+ 才有
    ///   → `#available` 兜底：低版本原样返回，继续走 `isMovableByWindowBackground`
    ///   的旧路径（两者叠加不冲突）。
    @ViewBuilder
    func macWindowDragGesture() -> some View {
        if #available(macOS 15.0, *) {
            gesture(WindowDragGesture())
        } else {
            self
        }
    }
}
