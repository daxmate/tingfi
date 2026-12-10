//
//  GuideDemoScenes.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 自动引导分镜；Mac 设置页不含帮助目录）
//
//  每条演示进场时只播一次（3.2s，phase 0→1），播完停在「该手势的结果状态」。
//  六个分镜都是**可交互沙盒的一个快照**：复用同一套手机播放页 / 歌词页 / 搜索页组件，
//  只把「此刻的手指动作与页面位移」按相位插值。用户一碰即由 GuideDemoView 切回真实状态。
//

import SwiftUI

/// 自动引导分镜（按 kind 分派；phase 由 GuideDemoView 的 TimelineView 提供）
struct GuideDemoIntroScene: View {
    let kind: GuideDemoKind
    let phase: Double
    let accentColor: Color

    private var song: DemoSong { DemoSong.forKind(kind) }

    var body: some View {
        ZStack {
            switch kind {
            case .artworkSwipe:
                artworkSwipe
            case .pullClose:
                pullClose
            case .expandControls:
                expandControls
            case .openFullLyrics:
                openFullLyrics
            case .searchLyrics:
                searchLyrics
            case .karaokeEnter:
                karaokeEnter
            case .karaokeControls:
                karaokeControls
            case .karaokeExit:
                karaokeExit
            case .none:
                EmptyView()
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .background(Color(hex: "08080C"))
        .clipped()
    }

    // MARK: 封面左右滑动切歌

    /// 当前封面滑出、下一首从右侧滑入；标题 / 艺人 / 歌词与毛玻璃底色同步换。
    /// 播完停在第二首的播放页（与 settleIntro 的 songIndex + 1 一致）。
    private var artworkSwipe: some View {
        let current = DemoSong.all[0]
        let next = DemoSong.all[1]
        let slide = outQuint(ramp(phase, 0.30, 0.72))
        return ZStack {
            DemoPhoneBackdropPair(song: current, incoming: next, slide: slide)
            DemoPlayerCard(song: current, incoming: next, slide: slide)
            chevron("chevron.left", x: DesignTokens.space8, opacity: 0.15 + 0.6 * min(1, slide * 2))
            chevron("chevron.right", x: DemoPhoneMetrics.width - DesignTokens.space8, opacity: 0.15)
        }
    }

    // MARK: 下拉收起播放页

    /// 卡片整体下移缩小淡出（顶部抓手先给方向暗示），末段淡回起点。
    /// 播完停在播放页（与 settleIntro 的 no-op 一致）。
    private var pullClose: some View {
        let pull = outQuint(ramp(phase, 0.08, 0.56))
        let back = ease(ramp(phase, 0.74, 0.96))
        let lift = pull * (1 - back)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPlayerCard(song: song)
                .scaleEffect(CGFloat(1 - 0.16 * lift), anchor: .bottom)
                .offset(y: CGFloat(lift) * DemoPhoneMetrics.height * 1.12)
                .opacity(1 - 0.92 * lift)
            Image(systemName: "arrow.down")
                .font(.system(size: DesignTokens.font16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .position(x: DemoPhoneMetrics.width - DesignTokens.space16, y: DemoPhoneMetrics.cardTop + DesignTokens.space16)
                .opacity(1 - pull)
        }
    }

    // MARK: 上滑展开更多控制

    /// 底部控制条上方长出面板（三个入口 + 指示点），展开时歌词淡下去。
    /// 播完停在面板打开状态。
    private var expandControls: some View {
        let open = ease(ramp(phase, 0.18, 0.55))
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPlayerCard(song: song, panel: open, dimmed: open)
            Image(systemName: "chevron.up")
                .font(.system(size: DesignTokens.font16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8 * (1 - open)))
                .position(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height - DesignTokens.space64)
        }
    }

    // MARK: 进入全屏歌词

    /// 手指落到小歌词窗 → 点按高亮 → 卡片向左滑出 → 全屏歌词。
    /// 播完停在歌词页。
    private var openFullLyrics: some View {
        let approach = outQuint(ramp(phase, 0.05, 0.26))
        let tap = ramp(phase, 0.26, 0.40)
        let slide = outQuint(ramp(phase, 0.44, 0.78))
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneLyrics(song: song, progress: 1)
                .opacity(slide)
            DemoPlayerCard(song: song, highlight: tap)
                .offset(x: -CGFloat(slide) * DemoPhoneMetrics.width * 1.05)
            DemoFinger(tap: tap)
                .position(
                    x: DemoPhoneMetrics.width * (0.94 - 0.44 * CGFloat(approach)),
                    y: DemoPhoneMetrics.coverTop + DemoPhoneMetrics.coverSize + 78
                )
                .opacity(ramp(phase, 0.03, 0.10) * (1 - ramp(phase, 0.42, 0.50)))
            chevron("chevron.left", x: DesignTokens.space12, opacity: ease(ramp(phase, 0.42, 0.54)) * (1 - ramp(phase, 0.78, 0.90)))
        }
    }

    // MARK: 歌词搜索

    /// 卡片向右滑出 → 搜索页逐字输入「我把最」→ 三条结果依次淡入（第二条主题色）。
    /// 播完停在搜索页且结果已显示。
    private var searchLyrics: some View {
        let slide = outQuint(ramp(phase, 0.08, 0.36))
        let typed = min(3, Int(floor(ramp(phase, 0.40, 0.66) * 3.001)))
        let appear = ramp(phase, 0.68, 0.88)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneSearch(song: song, typed: typed, appear: appear, accentColor: accentColor)
                .opacity(slide)
            DemoPlayerCard(song: song)
                .offset(x: CGFloat(slide) * DemoPhoneMetrics.width * 1.05)
            chevron(
                "chevron.right",
                x: DemoPhoneMetrics.width - DesignTokens.space12,
                opacity: ease(ramp(phase, 0.06, 0.18)) * (1 - 0.6 * ramp(phase, 0.34, 0.48))
            )
        }
    }

    // MARK: 跟唱·开启

    /// 双击 → 中间行逐字亮起、控制条从下方 back 缓动升起、右上麦克风角标点亮。
    private var karaokeEnter: some View {
        let progress = ramp(phase, 0.42, 0.90)
        let rise = backOut(ramp(phase, 0.28, 0.54))
        let tap = ramp(phase, 0.06, 0.18)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneLyrics(song: song, progress: progress)
            DemoFinger(tap: tap)
                .position(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height * 0.48)
                .opacity(1 - ramp(phase, 0.28, 0.36))
            DemoKaraokeBar(accentColor: accentColor, visible: rise)
            micBadge.opacity(rise)
        }
    }

    // MARK: 跟唱·操作

    /// 点第二行跳句 → 整行亮；AB 脉冲 → 两行之间出现区间色块；倍速 / 循环各轻脉冲一次。
    private var karaokeControls: some View {
        let jumped = phase >= 0.16
        let band = ramp(phase, 0.48, 0.60)
        let whole: Set<Int> = band > 0 ? [1, 2] : (jumped ? [1] : [])
        let tap = ramp(phase, 0.06, 0.20)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(accentColor.opacity(0.16))
                .frame(
                    width: DemoPhoneMetrics.width * 0.82,
                    height: DemoPhoneMetrics.height * 0.18
                )
                .position(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height * 0.53)
                .opacity(band)
            DemoPhoneLyrics(song: song, progress: 0, whole: whole)
            DemoFinger(tap: tap)
                .position(x: DemoPhoneMetrics.width * 0.42, y: DemoPhoneMetrics.height * 0.48)
                .opacity(1 - ramp(phase, 0.54, 0.62))
            DemoKaraokeBar(
                accentColor: accentColor,
                visible: 1,
                abPulse: pulse(phase, at: 0.34),
                speedPulse: pulse(phase, at: 0.66),
                loopPulse: pulse(phase, at: 0.78)
            )
            micBadge
        }
    }

    // MARK: 跟唱·退出

    /// 逐字高亮停住 → 歌词退回整行普通色 → 控制条向下收起。
    private var karaokeExit: some View {
        let frozen = 0.35 + min(ramp(phase, 0.04, 0.28), 0.25)
        let plain = ramp(phase, 0.44, 0.68)
        let progress = frozen * (1 - plain)
        let bar = 1 - ease(ramp(phase, 0.40, 0.62))
        let tap = ramp(phase, 0.06, 0.18)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneLyrics(song: song, progress: progress, plain: plain)
            DemoFinger(tap: tap)
                .position(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height * 0.48)
                .opacity(1 - ramp(phase, 0.30, 0.38))
            DemoKaraokeBar(accentColor: accentColor, visible: bar)
            micBadge.opacity(bar)
        }
    }

    // MARK: 零件

    private var micBadge: some View {
        Image(systemName: "music.mic")
            .font(.system(size: DesignTokens.font16, weight: .medium))
            .foregroundStyle(accentColor.opacity(0.9))
            .position(x: DemoPhoneMetrics.width - DesignTokens.space16, y: DesignTokens.space16)
    }

    private func chevron(_ name: String, x: CGFloat, opacity: Double) -> some View {
        Image(systemName: name)
            .font(.system(size: DesignTokens.font18, weight: .semibold))
            .foregroundStyle(.white.opacity(opacity))
            .position(x: x, y: DemoPhoneMetrics.height / 2)
    }
}

/// 单次点按脉冲：center 附近 ±halfWidth 内 0 → 1 → 0
private func pulse(_ phase: Double, at center: Double, halfWidth: Double = 0.05) -> Double {
    let distance = abs(phase - center)
    guard distance < halfWidth else { return 0 }
    return ease(1 - distance / halfWidth)
}
