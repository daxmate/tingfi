//
//  KaraokeControlBar.swift
//  TingFi
//
//  跟唱模式底部控制条：播放控制三键 + 倍速 / 单句循环 / AB 循环（对齐桌面 ControlBar 语义）
//

import SwiftUI

/// 跟唱模式控制条（桌面 ControlBar 的 iOS 版）：播放控制三键 + 模式三按钮。
/// - 播放控制：上一句 / 播放暂停 / 下一句（歌词行级，用户 2026-08-29 拍板）
/// - 倍速：点击弹出速度菜单（除当前档位外的其他速度点选），非 1.0 高亮
/// - 单句循环：点击切换，开启高亮
/// - AB 循环：单击切换（用户 2026-08-29 拍板：不用长按）——未启用 → 以当前句为 A
///   进入等选终点态（显示 "AB…" + 提示），已启用 → 单击退出
/// 状态全部读自注入的 KaraokeController（本组件只消费，不做决策）。
struct KaraokeControlBar: View {
    @Environment(KaraokeController.self) private var karaoke
    @Environment(PlayerEngine.self) private var playerEngine
    /// 当前歌曲歌词（与播放页同一份 currentLyrics）：对齐按钮可用性判据的输入。
    let lyrics: Lyrics?
    /// 歌词是否仍在加载（入口提示要区分「没歌词」与「还没加载完」）。
    var lyricsLoading = false
    /// 当前曲目是否已有对齐产物（按钮「已对齐过」标记；切歌 / 对齐产物变化时刷新）
    @State private var hasAlignedLyrics = false

    /// 当前句 index（AB 单击取 A 点）；还没到第一句时为 nil
    private var currentLineIndex: Int? {
        LyricTiming.activeLineIndex(time: playerEngine.progress.playbackTime, in: karaoke.currentLines)
    }

    /// 等选终点态：AB 已启用但 b 未设（长按后、点歌词设终点前）
    private var isWaitingABEnd: Bool {
        guard let ab = karaoke.abLoop else { return false }
        return ab.b == nil
    }

    private var abLabel: String {
        isWaitingABEnd ? "AB…" : "AB"
    }

    var body: some View {
        // 版式全在 KaraokeBarContent（真机与帮助页演示共用）；这里只取 controller / engine 的值与动作。
        KaraokeBarContent(
            playing: playerEngine.isPlaying,
            speed: karaoke.speed,
            isSingleLineLoop: karaoke.isSingleLineLoop,
            abLoop: karaoke.abLoop,
            entryNotice: LyricAlignmentActions.controller.entryNotice,
            hasAlignedLyrics: hasAlignedLyrics,
            canAlign: isLyricAlignmentAvailable,
            speedOptions: KaraokeController.speedLevels.filter { $0 != karaoke.speed },
            onPrevious: { karaoke.stepLine(delta: -1, currentTime: playerEngine.progress.playbackTime) },
            onPlayPause: {
                if playerEngine.isPlaying {
                    playerEngine.pause()
                } else {
                    playerEngine.play()
                }
            },
            onNext: { karaoke.stepLine(delta: 1, currentTime: playerEngine.progress.playbackTime) },
            onSelectSpeed: { karaoke.setSpeed($0) },
            onToggleSingleLineLoop: { karaoke.toggleSingleLineLoop() },
            onToggleAB: {
                if karaoke.abLoop != nil {
                    karaoke.exitABLoop()
                } else {
                    guard let index = currentLineIndex else { return }
                    #if os(iOS)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                    karaoke.enterABLoop(currentLine: index)
                }
            },
            onAlign: openLyricAlignment
        )
        // 「已对齐过」标记：切歌 / 进入跟唱页 / 对齐产物变化时刷新（不在 body 里每帧查盘）
        .task(id: playerEngine.currentTrack?.stableId) {
            refreshAlignedLyricsState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .lyricsDidChange)) { note in
            guard let stableId = note.object as? String,
                  stableId == playerEngine.currentTrack?.stableId else { return }
            refreshAlignedLyricsState()
        }
    }

    /// 当前曲目能否对齐（视图只读结果）。
    private var isLyricAlignmentAvailable: Bool {
        guard let track = playerEngine.currentTrack else { return false }
        return LyricAlignmentActions.canOfferTimelineAnalysis(for: track, lyrics: lyrics)
    }

    /// 点击：先立刻给可见反馈（准备中 / 已在对齐 / 无同步歌词 / 歌词加载中），
    /// 可跑才走既有对齐流程。判据与开跑都收在 LyricAlignmentActions（与播放页同一套）。
    private func openLyricAlignment() {
        guard let track = playerEngine.currentTrack else { return }
        LyricAlignmentActions.handleEntryTap(for: track, lyrics: lyrics, lyricsLoading: lyricsLoading)
    }

    /// 刷新「已对齐过」标记（判据 = LyricAlignmentFeature.isAligned，经 Actions 收口）。
    private func refreshAlignedLyricsState() {
        hasAlignedLyrics = LyricAlignmentActions.isAligned(for: playerEngine.currentTrack)
    }
}

// MARK: - Preview

#Preview {
    KaraokeControlBar(lyrics: nil)
        .environment(\.appAccentColor, .blue)
        .padding()
}
