//
//  GuideDemoPlayer.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 可交互演示的播放页；Mac 设置页不含帮助目录）
//
//  200×434 手机沙盒里的「真实播放页」：真封面（GuideDemoArtwork 原生绘制）+ 真毛玻璃底
//  + 真字号层级，全部按手机尺寸重新排版。播放页 / 全屏歌词 / 歌词搜索三个页面都在这里，
//  跟唱控制条在 GuideDemoKaraoke，自动引导的分镜在 GuideDemoScenes。
//  状态由 GuideDemoState 持有；本文件的视图只接渲染参数（封面滑动、面板展开、逐字进度）。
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

/// 播放页卡片：抓手 + 封面 / 标题 / 艺人 / 三行小歌词 + 进度 + 控制 + 更多控制面板。
/// incoming / slide 用于切歌（当前曲目滑出、下一首从反侧滑入），其余参数供引导分镜复用。
struct DemoPlayerCard: View {
    let song: DemoSong
    var incoming: DemoSong?
    var slide: Double = 0
    var highlight: Double = 0
    var panel: Double = 0
    var dimmed: Double = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let w = size.width
            let h = size.height
            let cardWidth = w - DemoPhoneMetrics.cardInset * 2
            let cardHeight = h - DemoPhoneMetrics.cardTop - DemoPhoneMetrics.cardInset
            ZStack {
                RoundedRectangle(cornerRadius: DemoPhoneMetrics.cardCorner)
                    .fill(.ultraThinMaterial)
                    .frame(width: cardWidth, height: cardHeight)
                    .overlay {
                        RoundedRectangle(cornerRadius: DemoPhoneMetrics.cardCorner)
                            .strokeBorder(.white.opacity(0.10), lineWidth: 1)
                    }
                    .overlay {
                        LinearGradient(
                            colors: [.white.opacity(0.12), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                        .clipShape(RoundedRectangle(cornerRadius: DemoPhoneMetrics.cardCorner))
                        .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 9)
                    .position(x: w / 2, y: DemoPhoneMetrics.cardTop + cardHeight / 2)

                textBlock(song: song, width: w)
                    .offset(x: -CGFloat(slide) * cardWidth * 0.55)
                    .opacity(1 - slide)
                if let incoming {
                    textBlock(song: incoming, width: w)
                        .offset(x: CGFloat(1 - slide) * cardWidth * 0.55)
                        .opacity(slide)
                }

                progressRow(song: song, width: w, height: h)
                    .opacity(1 - 0.8 * dimmed)
                controlsRow(width: w, height: h)
                    .opacity(1 - 0.8 * dimmed)
                panelView(width: w, height: h)
            }
            .frame(width: w, height: h)
        }
    }

    // MARK: 封面 / 文字

    private func textBlock(song: DemoSong, width: CGFloat) -> some View {
        ZStack {
            Capsule()
                .fill(.white.opacity(0.22))
                .frame(width: 32, height: 5)
                .position(x: width / 2, y: DemoPhoneMetrics.cardTop + 7)

            DemoCoverFrame(side: DemoPhoneMetrics.coverSize) {
                DemoCoverArt(song: song)
            }
            .position(x: width / 2, y: DemoPhoneMetrics.coverTop + DemoPhoneMetrics.coverSize / 2)

            VStack(spacing: DesignTokens.space2) {
                Text(song.title)
                    .font(.system(size: DesignTokens.font15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                Text(song.artist)
                    .font(.system(size: DesignTokens.font12))
                    .foregroundStyle(.white.opacity(0.62))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .position(
                x: width / 2,
                y: DemoPhoneMetrics.coverTop + DemoPhoneMetrics.coverSize + 27
            )

            miniLyrics(song: song, width: width)
                .position(
                    x: width / 2,
                    y: DemoPhoneMetrics.coverTop + DemoPhoneMetrics.coverSize + 78
                )
        }
    }

    /// 小歌词窗：三行真实歌词，中间一行是当前句（点按高亮）
    private func miniLyrics(song: DemoSong, width: CGFloat) -> some View {
        VStack(spacing: DesignTokens.space2) {
            Text(song.lyrics[0])
                .font(.system(size: DesignTokens.font13))
                .foregroundStyle(.white.opacity(0.34))
            Text(song.lyrics[2])
                .font(.system(size: DesignTokens.font16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5 + 0.46 * highlight))
            Text(song.lyrics[3])
                .font(.system(size: DesignTokens.font13))
                .foregroundStyle(.white.opacity(0.34))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .multilineTextAlignment(.center)
        .frame(width: width * 0.86)
    }

    // MARK: 进度 / 控制

    private func progressRow(song: DemoSong, width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: DesignTokens.space4) {
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.92), .white.opacity(0.55)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: width * 0.38)
            }
            .frame(height: 3)
            HStack {
                Text("1:24")
                Spacer(minLength: DesignTokens.space0)
                Text(song.duration)
            }
            .font(.system(size: DemoPhoneMetrics.smallFont))
            .foregroundStyle(.white.opacity(0.34))
            .monospacedDigit()
        }
        .frame(width: width - DesignTokens.space40)
        .position(x: width / 2, y: height - DesignTokens.space64)
    }

    private func controlsRow(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: DesignTokens.space24) {
            controlButton(icon: "backward.fill", big: false)
            controlButton(icon: "play.fill", big: true)
            controlButton(icon: "forward.fill", big: false)
        }
        .position(x: width / 2, y: height - 43)
    }

    private func controlButton(icon: String, big: Bool) -> some View {
        Circle()
            .fill(.white.opacity(big ? 0.14 : 0.08))
            .overlay {
                Image(systemName: icon)
                    .font(.system(size: big ? DesignTokens.font20 : DesignTokens.font17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: big ? 42 : 34, height: big ? 42 : 34)
            .overlay {
                Circle().strokeBorder(.white.opacity(0.09), lineWidth: 1)
            }
    }

    // MARK: 更多控制面板

    private func panelView(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: DesignTokens.space6) {
            HStack(spacing: DesignTokens.space24) {
                panelItem(icon: "list.bullet", title: "播放列表")
                panelItem(icon: "text.alignleft", title: "歌词")
                panelItem(icon: "waveform", title: "音质")
            }
            HStack(spacing: DesignTokens.space6) {
                ForEach(0 ..< 3, id: \.self) { _ in
                    Circle()
                        .fill(.white.opacity(0.3))
                        .frame(width: 4, height: 4)
                }
            }
        }
        .padding(.top, DesignTokens.space10)
        .frame(width: width - DesignTokens.space24, height: 86, alignment: .top)
        .background(
            Color(hex: "16161C").opacity(0.94),
            in: RoundedRectangle(cornerRadius: DesignTokens.radius12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))
        .scaleEffect(x: 1, y: CGFloat(0.72 + 0.28 * panel), anchor: .bottom)
        .offset(y: CGFloat(1 - panel) * DesignTokens.space12)
        .opacity(panel)
        .position(x: width / 2, y: height - DemoPhoneMetrics.panelBottomInset - 43)
        .allowsHitTesting(false)
    }

    private func panelItem(icon: String, title: String) -> some View {
        VStack(spacing: DesignTokens.space6) {
            Image(systemName: icon)
                .font(.system(size: DesignTokens.font16, weight: .regular))
            Text(title)
                .font(.system(size: DesignTokens.font9))
        }
        .foregroundStyle(.white.opacity(0.72))
    }
}

extension DemoPhoneMetrics {
    /// 面板底边与手机底边的间距（给控制条留位）
    static let panelBottomInset: CGFloat = 72
}

// MARK: - 封面外框

/// 封面外框：圆角 16 + 1px 白色 0.14 内描边 + 顶部内高光 + 投影
struct DemoCoverFrame<Content: View>: View {
    let side: CGFloat
    private let content: Content

    init(side: CGFloat, @ViewBuilder content: () -> Content) {
        self.side = side
        self.content = content()
    }

    var body: some View {
        content
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.radius16)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 1)
            }
            .overlay {
                LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
            }
            .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
    }
}

// MARK: - 全屏歌词页

/// 全屏歌词：标题 + 三行，中间一行逐字点亮。
/// progress 1 = 整行白；0 = 除首字外全灰（跟唱刚起步）；plain 把逐字色退回普通歌词色（退出跟唱）。
struct DemoPhoneLyrics: View {
    let song: DemoSong
    var progress: Double = 1
    var plain: Double = 0
    var whole: Set<Int> = []
    var showsHeader = true

    private let lineYs: [CGFloat] = [0.38, 0.48, 0.58]

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack {
                Color.black.opacity(0.38)
                if showsHeader {
                    Text("正在播放")
                        .font(.system(size: DesignTokens.font9, weight: .medium))
                        .kerning(1.8)
                        .foregroundStyle(.white.opacity(0.34))
                        .position(x: w / 2, y: h * 0.13)
                }
                ForEach(0 ..< 3, id: \.self) { row in
                    lyricRow(text: song.lyrics[[0, 2, 3][row]], row: row, width: w)
                        .position(x: w / 2, y: h * lineYs[row])
                }
            }
            .frame(width: w, height: h)
        }
        .background(.ultraThinMaterial)
    }

    private func lyricRow(text: String, row: Int, width: CGFloat) -> some View {
        let characters = Array(text)
        let lit = progress * Double(characters.count)
        let active = row == 1
        return HStack(spacing: DesignTokens.space0) {
            ForEach(Array(characters.enumerated()), id: \.offset) { item in
                Text(String(item.element))
                    .font(
                        .system(
                            size: active ? DesignTokens.font16 : DesignTokens.font13,
                            weight: active ? .semibold : .regular
                        )
                    )
                    .foregroundStyle(
                        .white.opacity(color(row: row, index: item.offset, lit: lit, whole: whole.contains(row)))
                    )
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: width * 0.84)
    }

    private func color(row: Int, index: Int, lit: Double, whole: Bool) -> Double {
        if whole { return 0.96 }
        guard row == 1 else { return 0.34 }
        if plain > 0 { return 0.62 * plain + 0.30 * (1 - plain) }
        return Double(index) + 0.5 < lit ? 0.96 : 0.30
    }
}

// MARK: - 歌词搜索页

/// 搜索页：搜索框（放大镜 + 逐字输入）+ 三条结果（第二条主题色选中）
struct DemoPhoneSearch: View {
    let song: DemoSong
    let typed: Int
    let appear: Double
    let accentColor: Color

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let songs = DemoSong.all
            let start = songs.firstIndex { $0.id == song.id } ?? 0
            let rows = (0 ..< 3).map { songs[(start + 1 + $0) % songs.count] }
            let word = Array(song.lyrics[2].prefix(3))
            ZStack(alignment: .top) {
                field(width: w, word: word)
                VStack(spacing: DesignTokens.space6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { item in
                        row(song: item.element, selected: item.offset == 1, width: w)
                            .opacity(rowOpacity(index: item.offset))
                    }
                }
                .position(x: w / 2, y: h * 0.64)
            }
            .frame(width: w, height: h)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.42))
        }
    }

    private func rowOpacity(index: Int) -> Double {
        let local = appear * 3 - Double(index)
        return min(1, max(0, local))
    }

    private func field(width: CGFloat, word: [Character]) -> some View {
        HStack(spacing: DesignTokens.space8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DesignTokens.font12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
            Text(String(word.prefix(typed)))
                .font(.system(size: DesignTokens.font13))
                .foregroundStyle(.white.opacity(0.86))
            Rectangle()
                .fill(accentColor)
                .frame(width: 1.5, height: 15)
                .opacity(typed > 0 ? 1 : 0.6)
            Spacer(minLength: DesignTokens.space0)
        }
        .padding(.horizontal, DesignTokens.space12)
        .frame(width: width * 0.86, height: 34)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .strokeBorder(.white.opacity(0.10), lineWidth: 1)
        }
        .position(x: width / 2, y: 52)
    }

    private func row(song: DemoSong, selected: Bool, width: CGFloat) -> some View {
        HStack(spacing: DesignTokens.space8) {
            DemoCoverArt(song: song, showsCaption: false)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius6))
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("\(song.title) · \(song.artist)")
                    .font(.system(size: DesignTokens.font12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                Text(song.lyrics[1])
                    .font(.system(size: DesignTokens.font9))
                    .foregroundStyle(.white.opacity(0.34))
            }
            .lineLimit(1)
            Spacer(minLength: DesignTokens.space0)
        }
        .padding(.horizontal, DesignTokens.space8)
        .frame(width: width * 0.86, height: 40)
        .background(
            .white.opacity(selected ? 0.14 : 0.06),
            in: RoundedRectangle(cornerRadius: DesignTokens.radius10)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius10)
                .strokeBorder(
                    selected ? accentColor.opacity(0.7) : .white.opacity(0.06),
                    lineWidth: 1
                )
        }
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
