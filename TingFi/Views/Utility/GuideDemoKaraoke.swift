//
//  GuideDemoKaraoke.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 跟唱演示；Mac 设置页不含帮助目录）
//
//  跟唱层 1:1 复刻真实 KaraokeControlBar：三键行（上一句 / 播放暂停 / 下一句）
//  + 胶囊行（倍速 / 单句循环 / AB / 歌词对齐），几何全部 ×0.51 缩到 200×434 沙盒。
//  控制条没有底板、没有文字标签（真实 App 也没有）；胶囊各自带 ultraThinMaterial。
//  几何集中在 DemoKaraokeMetrics.rects：视图画的和点按命中共用同一份，不会错位。
//  演示与真实播放零耦合：不读 PlayerEngine / KaraokeController 的运行态（只借倍速档位常量）。
//

import SwiftUI

/// 跟唱层渲染快照：沙盒读 GuideDemoState，自动分镜按相位现算，两者共用同一套绘制
struct DemoKaraokeSnapshot {
    var line: Int
    var playing: Bool
    var speed: Double
    var loop: Bool
    var abStart: Int?
    var abEnd: Int?
    var progress: Double
    var visible: Double
    /// 0 = 跟唱着色（逐字点亮）；1 = 普通歌词色（退出跟唱）
    var plain: Double
    var notice: String?
    var speedMenuOpen: Bool
    var pressed: DemoKaraokeKey?

    init(
        line: Int = 0,
        playing: Bool = true,
        speed: Double = 1.0,
        loop: Bool = false,
        abStart: Int? = nil,
        abEnd: Int? = nil,
        progress: Double = 0,
        visible: Double = 1,
        plain: Double = 0,
        notice: String? = nil,
        speedMenuOpen: Bool = false,
        pressed: DemoKaraokeKey? = nil
    ) {
        self.line = line
        self.playing = playing
        self.speed = speed
        self.loop = loop
        self.abStart = abStart
        self.abEnd = abEnd
        self.progress = progress
        self.visible = visible
        self.plain = plain
        self.notice = notice
        self.speedMenuOpen = speedMenuOpen
        self.pressed = pressed
    }
}

/// 跟唱条上的键（按下反馈 / 命中判定共用）
enum DemoKaraokeKey: Hashable {
    case prev
    case play
    case next
    case speed
    case loop
    case ab
    case align
}

/// 跟唱层几何（200×434，缩放 ×0.51）
struct DemoKaraokeLayout {
    let bar: CGRect
    let prev: CGRect
    let play: CGRect
    let next: CGRect
    let speed: CGRect
    let loop: CGRect
    let ab: CGRect
    let align: CGRect
    let speedMenu: CGRect
    let speedOptions: [CGRect]
    let notice: CGRect
    let lyricRects: [CGRect]

    func lyricIndex(at point: CGPoint) -> Int? {
        lyricRects.firstIndex { $0.contains(point) }
    }

}

enum DemoKaraokeMetrics {
    /// 五行歌词的纵向位置（占沙盒高度比例）：全屏歌词中部、控制条之上
    static let lineFractions: [CGFloat] = [0.30, 0.39, 0.48, 0.57, 0.66]

    /// 倍速档位：读真实 KaraokeController.speedLevels；读不到时镜像常用四档。
    /// KaraokeController 是 @MainActor，读它的静态档位也必须留在主线程。
    @MainActor
    static func speedOptions(excluding current: Double) -> [Double] {
        let levels = KaraokeController.speedLevels.isEmpty
            ? [0.75, 1.0, 1.25, 1.5]
            : KaraokeController.speedLevels
        return levels.filter { $0 != current }
    }

    static func rects(width: CGFloat, height: CGFloat, optionCount: Int) -> DemoKaraokeLayout {
        let s = DemoPhoneMetrics.s
        let barWidth = width - s(32)
        let barBottom = height - s(16)
        let pillHeight = s(32)
        let rowGap = s(10)
        let bigButton = s(54)
        let smallButton = s(42)
        let barHeight = pillHeight + rowGap + bigButton
        let bar = CGRect(x: (width - barWidth) / 2, y: barBottom - barHeight, width: barWidth, height: barHeight)

        let buttonCenterY = barBottom - bigButton / 2
        let prevCenterX = width / 2 - s(72)
        let nextCenterX = width / 2 + s(72)
        let prev = CGRect(
            x: prevCenterX - smallButton / 2,
            y: buttonCenterY - smallButton / 2,
            width: smallButton,
            height: smallButton
        )
        let play = CGRect(
            x: width / 2 - bigButton / 2,
            y: buttonCenterY - bigButton / 2,
            width: bigButton,
            height: bigButton
        )
        let next = CGRect(
            x: nextCenterX - smallButton / 2,
            y: buttonCenterY - smallButton / 2,
            width: smallButton,
            height: smallButton
        )

        let pillWidths: [CGFloat] = [s(58), s(45), s(50), s(45)]
        let pillSpacing = s(10)
        let totalWidth = pillWidths.reduce(0, +) + pillSpacing * 3
        var pillX = width / 2 - totalWidth / 2
        let pillY = bar.minY
        var pillRects: [CGRect] = []
        for pillWidth in pillWidths {
            pillRects.append(CGRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight))
            pillX += pillWidth + pillSpacing
        }

        let optionHeight = s(20)
        let menuWidth = s(62)
        let menuHeight = optionHeight * CGFloat(max(optionCount, 1))
        let menu = CGRect(
            x: pillRects[0].midX - menuWidth / 2,
            y: pillRects[0].minY - s(6) - menuHeight,
            width: menuWidth,
            height: menuHeight
        )
        let speedOptions = (0 ..< max(optionCount, 0)).map { index in
            CGRect(
                x: menu.minX,
                y: menu.minY + optionHeight * CGFloat(index),
                width: menu.width,
                height: optionHeight
            )
        }

        let notice = CGRect(
            x: width / 2 - s(90),
            y: bar.minY - s(24),
            width: s(180),
            height: s(18)
        )

        let lyricWidth = width * 0.84
        let lyricHeight = s(26)
        let lyricRects = lineFractions.map { fraction in
            CGRect(
                x: (width - lyricWidth) / 2,
                y: height * fraction - lyricHeight / 2,
                width: lyricWidth,
                height: lyricHeight
            )
        }

        return DemoKaraokeLayout(
            bar: bar,
            prev: prev,
            play: play,
            next: next,
            speed: pillRects[0],
            loop: pillRects[1],
            ab: pillRects[2],
            align: pillRects[3],
            speedMenu: menu,
            speedOptions: speedOptions,
            notice: notice,
            lyricRects: lyricRects
        )
    }
}

// MARK: - 跟唱层

/// 全屏歌词 + 跟唱控制条（一个快照渲染到底，自动分镜与可交互沙盒共用）
struct DemoKaraokeLayer: View {
    let snapshot: DemoKaraokeSnapshot
    let accentColor: Color
    /// 歌词行（与 DemoSong.lyricLines 同一份；行数与 DemoKaraokeMetrics.lineFractions 对齐）
    let lyrics: [String]
    var showsHeader = true
    /// false = 只画控制条（「进入跟唱」分镜要复用歌词页本身，保证与起点逐像素一致）
    var showsLyrics = true

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let layout = DemoKaraokeMetrics.rects(
                width: width,
                height: height,
                optionCount: DemoKaraokeMetrics.speedOptions(excluding: snapshot.speed).count
            )
            ZStack {
                if showsLyrics {
                    Color.black.opacity(0.38)

                    if showsHeader {
                        Text("正在播放")
                            .font(.system(size: DesignTokens.font9, weight: .medium))
                            .kerning(1.8)
                            .foregroundStyle(.white.opacity(0.34))
                            .position(x: width / 2, y: height * 0.13)
                    }

                    rangeBand(layout: layout)

                    ForEach(Array(lyrics.enumerated()), id: \.offset) { item in
                        if layout.lyricRects.indices.contains(item.offset) {
                            lyricRow(index: item.offset, text: item.element, rect: layout.lyricRects[item.offset])
                        }
                    }
                }

                bar(layout: layout)
                    .opacity(min(1, snapshot.visible * 1.25))
                    .offset(y: CGFloat(1 - snapshot.visible) * (layout.bar.height + DemoPhoneMetrics.s(16)))

                if let notice = snapshot.notice {
                    Text(notice)
                        .font(.system(size: DemoPhoneMetrics.s(11), weight: .medium))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, DemoPhoneMetrics.s(12))
                        .padding(.vertical, DemoPhoneMetrics.s(4))
                        .background(Capsule().fill(.ultraThinMaterial))
                        .position(x: layout.notice.midX, y: layout.notice.midY)
                        .transition(.opacity)
                }

                if snapshot.speedMenuOpen {
                    speedMenu(layout: layout)
                }
            }
            .frame(width: width, height: height)
        }
        .background {
            if showsLyrics {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
    }

    // MARK: AB 区间

    private var abRange: ClosedRange<Int>? {
        guard let start = snapshot.abStart, let end = snapshot.abEnd else { return nil }
        return min(start, end) ... max(start, end)
    }

    @ViewBuilder
    private func rangeBand(layout: DemoKaraokeLayout) -> some View {
        if let range = abRange, layout.lyricRects.indices.contains(range.upperBound) {
            let top = layout.lyricRects[range.lowerBound].minY - DemoPhoneMetrics.s(2)
            let bottom = layout.lyricRects[range.upperBound].maxY + DemoPhoneMetrics.s(2)
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(accentColor.opacity(0.16))
                .frame(width: layout.lyricRects[0].width, height: bottom - top)
                .position(x: layout.lyricRects[0].midX, y: (top + bottom) / 2)
        }
    }

    // MARK: 歌词行

    private func lyricRow(index: Int, text: String, rect: CGRect) -> some View {
        let active = index == snapshot.line
        let characters = Array(text)
        let lit = snapshot.progress * Double(characters.count)
        return HStack(spacing: DesignTokens.space0) {
            ForEach(Array(characters.enumerated()), id: \.offset) { item in
                Text(String(item.element))
                    .font(
                        .system(
                            size: active ? DesignTokens.font16 : DesignTokens.font13,
                            weight: active ? .semibold : .regular
                        )
                    )
                    .foregroundStyle(color(line: index, charIndex: item.offset, lit: lit))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }

    private func color(line: Int, charIndex: Int, lit: Double) -> Color {
        if let range = abRange, range.contains(line) {
            return accentColor.opacity(0.9)
        }
        guard line == snapshot.line else { return .white.opacity(0.34) }
        if snapshot.plain > 0 {
            // 退出跟唱：逐字色退回普通歌词色（照真实「歌词停住、颜色恢复」）
            return .white.opacity(0.30 + 0.32 * snapshot.plain)
        }
        return .white.opacity(Double(charIndex) + 0.5 < lit ? 0.96 : 0.30)
    }

    // MARK: 控制条

    private func bar(layout: DemoKaraokeLayout) -> some View {
        ZStack {
            roundButton(
                icon: "chevron.up",
                rect: layout.prev,
                fontSize: DemoPhoneMetrics.s(17),
                tint: .white.opacity(0.85),
                pressed: snapshot.pressed == .prev
            )
            roundButton(
                icon: snapshot.playing ? "pause.fill" : "play.fill",
                rect: layout.play,
                fontSize: DemoPhoneMetrics.s(22),
                tint: accentColor,
                pressed: snapshot.pressed == .play
            )
            roundButton(
                icon: "chevron.down",
                rect: layout.next,
                fontSize: DemoPhoneMetrics.s(17),
                tint: .white.opacity(0.85),
                pressed: snapshot.pressed == .next
            )

            pill(
                rect: layout.speed,
                highlighted: snapshot.speed != 1.0,
                pressed: snapshot.pressed == .speed
            ) {
                Text(String(format: "%.1f×", snapshot.speed))
            }
            pill(rect: layout.loop, highlighted: snapshot.loop, pressed: snapshot.pressed == .loop) {
                Image(systemName: "repeat")
            }
            pill(rect: layout.ab, highlighted: snapshot.abStart != nil, pressed: snapshot.pressed == .ab) {
                Text(snapshot.abStart == nil ? "AB" : (snapshot.abEnd == nil ? "AB…" : "AB"))
            }
            pill(rect: layout.align, highlighted: false, dimmed: true, pressed: snapshot.pressed == .align) {
                Image(systemName: "waveform.badge.magnifyingglass")
            }
        }
    }

    private func roundButton(
        icon: String,
        rect: CGRect,
        fontSize: CGFloat,
        tint: Color,
        pressed: Bool
    ) -> some View {
        Image(systemName: icon)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: rect.width, height: rect.height)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay {
                Circle()
                    .strokeBorder(
                        pressed ? accentColor.opacity(0.7) : .white.opacity(0.10),
                        lineWidth: pressed ? 1.5 : 1
                    )
            }
            .position(x: rect.midX, y: rect.midY)
    }

    private func pill<Content: View>(
        rect: CGRect,
        highlighted: Bool,
        dimmed: Bool = false,
        pressed: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .font(.system(size: DemoPhoneMetrics.s(13), weight: .semibold))
            .foregroundStyle(highlighted ? accentColor : (dimmed ? Color.white.opacity(0.3) : Color.white.opacity(0.85)))
            .frame(width: rect.width, height: rect.height)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().fill(highlighted ? accentColor.opacity(0.16) : Color.clear))
            .overlay(
                Capsule().strokeBorder(
                    highlighted ? accentColor.opacity(0.7) : (pressed ? accentColor.opacity(0.5) : .white.opacity(0.1)),
                    lineWidth: 1
                )
            )
            .position(x: rect.midX, y: rect.midY)
    }

    // MARK: 倍速菜单

    private func speedMenu(layout: DemoKaraokeLayout) -> some View {
        let options = DemoKaraokeMetrics.speedOptions(excluding: snapshot.speed)
        return VStack(spacing: DesignTokens.space0) {
            ForEach(Array(options.enumerated()), id: \.offset) { item in
                Text(String(format: "%.1f×", item.element))
                    .font(.system(size: DemoPhoneMetrics.s(12), weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: layout.speedMenu.width, height: layout.speedMenu.height)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: DesignTokens.radius10)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius10)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .position(x: layout.speedMenu.midX, y: layout.speedMenu.midY)
    }
}
