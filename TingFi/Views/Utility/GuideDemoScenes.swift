//
//  GuideDemoScenes.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 自动引导分镜；Mac 设置页不含帮助目录）
//
//  每条演示进场时只播一次（DemoPhoneMetrics.introDuration = 4.4s，phase 0→1）。
//  统一时间轴：0.00–0.06 静止起点 → 0.06–0.52 做动作 → 0.52–0.76 停住看结果
//  → 0.78–1.00 退回起点。分镜是**相位的纯函数**：净进度 t = action × (1 - retreat)，
//  phase == 1 时 t == 0，所以最后一帧与 GuideDemoState.resetToStart() 的起点画面一致，
//  下一帧切到可交互沙盒时不会跳变。六个分镜都复用同一套手机播放页 / 歌词页 / 搜索页 /
//  跟唱层组件，只把「此刻的手指动作与页面位移」按相位插值。用户一碰即切回真实状态。
//

import SwiftUI

/// 自动引导分镜（按 kind 分派；phase 由 GuideDemoView 的 TimelineView 提供）
struct GuideDemoIntroScene: View {
    let kind: GuideDemoKind
    let phase: Double
    let accentColor: Color

    private var song: DemoSong { DemoSong.forKind(kind) }
    private var lyrics: [String] { song.lyricLines }

    /// 动作进度（0→1）：0.06–0.52
    private var action: Double { ease(ramp(phase, 0.06, 0.52)) }
    /// 退回进度（0→1）：0.78–1.00
    private var retreat: Double { ease(ramp(phase, 0.78, 1.0)) }
    /// 净进度：相位到 1 时归零 ⇒ 画面回到起点
    private var t: Double { action * (1 - retreat) }

    var body: some View {
        ZStack {
            switch kind {
            case .artworkSwipe:
                artworkSwipe
            case .pullClose:
                pullClose
            case .expandControls:
                expandControls
            case .orderModes:
                orderModes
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
            case .smartLibrary, .syncPairing, .syncResult, .eqSettings, .appearance, .importFiles:
                // 第二类屏幕族走 GuideDemoFlowView（设置 / 库 / 同步），不用播放页分镜
                EmptyView()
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
    /// 停住看完第二首后反向滑回第一首（起点）。
    private var artworkSwipe: some View {
        let current = DemoSong.all[0]
        let next = DemoSong.all[1]
        let slide = outQuint(t)
        return ZStack {
            DemoPhoneBackdropPair(song: current, incoming: next, slide: slide)
            DemoPlayerCard(song: current, incoming: next, slide: slide, accentColor: accentColor)
            chevron("chevron.left", x: DemoPhoneMetrics.s(8), opacity: 0.15 + 0.6 * min(1, slide * 2))
            chevron("chevron.right", x: DemoPhoneMetrics.width - DemoPhoneMetrics.s(8), opacity: 0.15)
        }
    }

    // MARK: 下拉收起播放页

    /// 卡片整体下移缩小淡出，露出媒体库首页 + 底部迷你条；停一下再回到播放页。
    private var pullClose: some View {
        let lift = outQuint(t)
        return ZStack {
            DemoLibraryHome(dismiss: lift, accentColor: accentColor)
            DemoPhoneBackdrop(song: song)
                .opacity(1 - lift)
            DemoPlayerCard(song: song, accentColor: accentColor)
                .scaleEffect(CGFloat(1 - 0.16 * lift), anchor: .bottom)
                .offset(y: CGFloat(lift) * DemoPhoneMetrics.height * 1.12)
                .opacity(1 - 0.92 * lift)
            Image(systemName: "arrow.down")
                .font(.system(size: DesignTokens.font16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .position(
                    x: DemoPhoneMetrics.width - DemoPhoneMetrics.s(16),
                    y: DemoPhoneMetrics.s(DemoPhoneMetrics.safeAreaTop + PlayerChromeLayout.verticalPadding)
                )
                .opacity(1 - lift)
        }
    }

    // MARK: 上滑展开更多控制

    /// 三键行 + 进度条整体上推，三键行下方淡入一排 4 个透明图标（无底板、无压暗）。
    private var expandControls: some View {
        let open = ease(t)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPlayerCard(song: song, panel: open, accentColor: accentColor)
            Image(systemName: "chevron.up")
                .font(.system(size: DesignTokens.font16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8 * (1 - open)))
                .position(
                    x: DemoPhoneMetrics.width / 2,
                    y: DemoPhoneMetrics.height - DemoPhoneMetrics.s(64)
                )
        }
    }

    // MARK: 播放顺序四态

    /// 面板已展开（起点即展开）→ 连点 4 次顺序键：顺序 → 随机 → 循环列表 → 单曲循环，
    /// 停住看单曲循环，再退回顺序播放。
    private var orderModes: some View {
        let step = min(3, Int(floor(t * 4 + 0.0001)))
        let mode = PlaybackOrderMode(rawValue: step) ?? .sequential
        // 命中表是真机 pt，分镜画在沙盒坐标上 → 位置统一过 s() 缩回去
        let orderRect = DemoPlayerChrome.toolRowCells(panelOpen: true).first
            ?? CGRect(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height, width: 0, height: 0)
        let tap = max(
            pulse(t, at: 0.25, halfWidth: 0.08),
            max(pulse(t, at: 0.5, halfWidth: 0.08), max(pulse(t, at: 0.75, halfWidth: 0.08), pulse(t, at: 1.0, halfWidth: 0.08)))
        )
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPlayerCard(
                song: song,
                panel: 1,
                orderMode: mode,
                orderTap: tap,
                accentColor: accentColor
            )
            DemoFinger(tap: tap)
                .position(
                    x: DemoPhoneMetrics.s(orderRect.midX),
                    y: DemoPhoneMetrics.s(orderRect.midY)
                )
                .opacity(tap > 0 ? 1 : 0)
        }
    }

    // MARK: 进入全屏歌词

    /// 手指落到小歌词窗 → 点按高亮 → 卡片向左滑出 → 全屏歌词，停一下再滑回起点。
    private var openFullLyrics: some View {
        let tap = pulse(t, at: 0.10, halfWidth: 0.10)
        let slide = outQuint(ramp(t, 0.22, 0.72))
        // 小歌词窗命中带（真机 pt）→ 沙盒坐标
        let lyricsBand = DemoPlayerChrome.miniLyricsBand(panelOpen: false)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneLyrics(song: song, progress: 1)
                .opacity(slide)
            DemoPlayerCard(song: song, accentColor: accentColor)
                .offset(x: -CGFloat(slide) * DemoPhoneMetrics.width * 1.05)
            DemoFinger(tap: tap)
                .position(
                    x: DemoPhoneMetrics.s(lyricsBand.midX),
                    y: DemoPhoneMetrics.s(lyricsBand.midY)
                )
                .opacity(1 - ramp(t, 0.20, 0.32))
            chevron(
                "chevron.left",
                x: DemoPhoneMetrics.s(12),
                opacity: ease(ramp(t, 0.22, 0.36)) * (1 - ramp(t, 0.66, 0.78))
            )
        }
    }

    // MARK: 歌词搜索

    /// 卡片向右滑出 → 搜索页逐字输入 → 三条结果依次淡入（第二条主题色），停住再回去。
    private var searchLyrics: some View {
        let slide = outQuint(ramp(t, 0.08, 0.42))
        let typed = min(3, Int(floor(ramp(t, 0.44, 0.72) * 3.001)))
        let appear = ramp(t, 0.74, 0.92)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneSearch(song: song, typed: typed, appear: appear, accentColor: accentColor)
                .opacity(slide)
            DemoPlayerCard(song: song, accentColor: accentColor)
                .offset(x: CGFloat(slide) * DemoPhoneMetrics.width * 1.05)
            chevron(
                "chevron.right",
                x: DemoPhoneMetrics.width - DemoPhoneMetrics.s(12),
                opacity: ease(ramp(t, 0.06, 0.18)) * (1 - 0.6 * ramp(t, 0.34, 0.48))
            )
        }
    }

    // MARK: 跟唱·开启

    /// 双击歌词 → 控制条从下方升起、中间行逐字亮起；停住后回到「歌词页、无控制条」的起点。
    /// 起点与沙盒里的全屏歌词页完全一致（progress 1、无控制条），所以这里复用 DemoPhoneLyrics，
    /// 只把控制条叠上去。
    private var karaokeEnter: some View {
        var snapshot = DemoKaraokeSnapshot()
        snapshot.line = 0
        snapshot.visible = backOut(ramp(t, 0.14, 0.44))
        // 进入跟唱会从本句开头重新点亮：0.22 前保持歌词页的整行高亮，之后从 0 开始逐字
        let progress = t < 0.22 ? 1 : ramp(t, 0.30, 0.95)
        let tap = pulse(t, at: 0.08, halfWidth: 0.08)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoPhoneLyrics(song: song, progress: progress)
            DemoKaraokeLayer(
                snapshot: snapshot,
                accentColor: accentColor,
                lyrics: lyrics,
                showsHeader: false,
                showsLyrics: false
            )
            DemoFinger(tap: tap)
                .position(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height * 0.48)
                .opacity(1 - ramp(t, 0.16, 0.26))
            micBadge.opacity(ramp(t, 0.16, 0.32))
        }
    }

    // MARK: 跟唱·操作

    /// 点「下一句」→ 行高亮下移 → 点单句循环 → 点 AB（AB…）→ 点第 3 行设 B，
    /// 停住看区间高亮，再一路退回起点（行 0 / 循环关 / AB 清空）。
    private var karaokeControls: some View {
        var snapshot = DemoKaraokeSnapshot()
        snapshot.line = t > 0.14 ? 1 : 0
        snapshot.progress = t > 0.14 ? ramp(t, 0.18, 0.62) : 0
        snapshot.loop = t > 0.34
        if t > 0.54 { snapshot.abStart = 0 }
        if t > 0.74 { snapshot.abEnd = 3 }
        snapshot.visible = 1
        let tapAtLine = pulse(t, at: 0.10, halfWidth: 0.07)
        let tapLoop = pulse(t, at: 0.34, halfWidth: 0.06)
        let tapAB = pulse(t, at: 0.54, halfWidth: 0.06)
        let tapB = pulse(t, at: 0.74, halfWidth: 0.06)
        let layout = DemoKaraokeMetrics.rects(
            width: DemoPhoneMetrics.width,
            height: DemoPhoneMetrics.height,
            optionCount: DemoKaraokeMetrics.speedOptions(excluding: 1.0).count
        )
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoKaraokeLayer(snapshot: snapshot, accentColor: accentColor, lyrics: lyrics)
            DemoFinger(tap: max(tapAtLine, max(tapLoop, max(tapAB, tapB))))
                .position(fingerPoint(layout: layout, tapB: tapB, tapLoop: tapLoop, tapAB: tapAB))
                .opacity(max(tapAtLine, max(tapLoop, max(tapAB, tapB))) > 0 ? 1 : 0)
            micBadge
        }
    }

    /// 多步演示的手指位置：按当前激活的那一步落在对应控件上
    private func fingerPoint(layout: DemoKaraokeLayout, tapB: Double, tapLoop: Double, tapAB: Double) -> CGPoint {
        if tapB > 0, layout.lyricRects.indices.contains(3) {
            return CGPoint(x: layout.lyricRects[3].midX, y: layout.lyricRects[3].midY)
        }
        if tapAB > 0 { return CGPoint(x: layout.ab.midX, y: layout.ab.midY) }
        if tapLoop > 0 { return CGPoint(x: layout.loop.midX, y: layout.loop.midY) }
        if layout.lyricRects.indices.contains(1) {
            return CGPoint(x: layout.lyricRects[1].midX, y: layout.lyricRects[1].midY)
        }
        return CGPoint(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height / 2)
    }

    // MARK: 跟唱·退出

    /// 逐字高亮停住 → 歌词退回普通色 → 控制条向下收起；停住后再回到「跟唱中」的起点。
    private var karaokeExit: some View {
        var snapshot = DemoKaraokeSnapshot()
        let lit = ramp(t, 0.02, 0.30)
        let plain = ramp(t, 0.34, 0.60)
        snapshot.line = 0
        snapshot.progress = lit * 0.7
        snapshot.plain = plain
        snapshot.visible = 1 - ease(ramp(t, 0.46, 0.76))
        snapshot.playing = true
        let tap = pulse(t, at: 0.06, halfWidth: 0.06)
        return ZStack {
            DemoPhoneBackdrop(song: song)
            DemoKaraokeLayer(snapshot: snapshot, accentColor: accentColor, lyrics: lyrics)
            DemoFinger(tap: tap)
                .position(x: DemoPhoneMetrics.width / 2, y: DemoPhoneMetrics.height * 0.48)
                .opacity(1 - ramp(t, 0.14, 0.24))
            micBadge.opacity(snapshot.visible)
        }
    }

    // MARK: 零件

    private var micBadge: some View {
        Image(systemName: "music.mic")
            .font(.system(size: DesignTokens.font16, weight: .medium))
            .foregroundStyle(accentColor.opacity(0.9))
            .position(
                x: DemoPhoneMetrics.width - DemoPhoneMetrics.s(16),
                y: DesignTokens.space16
            )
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
