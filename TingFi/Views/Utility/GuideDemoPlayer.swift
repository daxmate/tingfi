//
//  GuideDemoPlayer.swift
//  TingFi
//
// target: ios-only（帮助详情页手势演示的播放页微缩版；Mac 设置页不含帮助目录）
//
//  演示卡的「真实播放页」骨架：真封面（GuideDemoArtwork 原生绘制）+ 真毛玻璃底
//  （封面模糊 18 + 饱和 1.6 + 黑 0.34，再叠 .ultraThinMaterial）+ 真字号层级。
//  六个手势演示里有五个在这里（封面滑动 / 下拉收起 / 展开控制 / 全屏歌词 / 歌词搜索），
//  跟唱三条在 GuideDemoKaraoke。全部用 phase（0..<1）算相位，Reduce Motion 由
//  GuideDemoView 统一改成三帧静态分镜。
//

import SwiftUI

// MARK: - 卡片骨架

/// 播放页卡片的玻璃面：.ultraThinMaterial + 1px 白色 0.10 描边 + 顶部 0.12 高光
struct DemoCardSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DesignTokens.radius16))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.radius16)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 1)
            }
            .overlay {
                LinearGradient(colors: [.white.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
            .shadow(color: .black.opacity(0.5), radius: 26, y: 12)
    }
}

/// 播放页卡片内容：抓手 + 封面 + 标题 / 艺人 + 三行小歌词。
/// 尺寸全部按卡片高度的比例算（220pt 卡内区约 196pt），任意宽度都不散架。
struct DemoPlayerContent: View {
    let song: DemoSong
    /// 中间行高亮（进入全屏歌词的点按反馈）
    var highlight: Double = 0
    var showsMiniLyrics = true

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let cover = min(w * 0.4, h * 0.42)
            ZStack {
                Capsule()
                    .fill(.white.opacity(0.22))
                    .frame(width: 34, height: 4)
                    .position(x: w / 2, y: h * 0.035)

                DemoCoverFrame(side: cover) {
                    DemoCoverArt(song: song)
                }
                .position(x: w / 2, y: h * 0.015 + cover / 2)

                VStack(spacing: DesignTokens.space2) {
                    Text(song.title)
                        .font(.system(size: DesignTokens.font16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                    Text(song.artist)
                        .font(.system(size: DesignTokens.font12))
                        .foregroundStyle(.white.opacity(0.62))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .position(x: w / 2, y: h * 0.535)

                if showsMiniLyrics {
                    miniLyrics(width: w)
                        .position(x: w / 2, y: h * 0.77)
                }
            }
        }
    }

    /// 小歌词窗：三行真实歌词，中间一行是当前句
    private func miniLyrics(width: CGFloat) -> some View {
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
        .frame(width: width * 0.9)
    }
}

// MARK: - 全屏歌词页

/// 全屏歌词（跟唱 / 进入全屏歌词共用）：标题 + 三行，中间一行逐字点亮。
/// charProgress 1 = 整行白；0 = 除首字外全灰（跟唱刚起步）；
/// plainBlend 1 = 逐字色退回普通歌词色（退出跟唱）。
struct DemoFullLyricsPage: View {
    let song: DemoSong
    var charProgress: Double = 1
    var plainBlend: Double = 0
    var showsHeader = true

    var body: some View {
        VStack(spacing: DesignTokens.space10) {
            if showsHeader {
                Text("正在播放")
                    .font(.system(size: DesignTokens.font9, weight: .medium))
                    .kerning(1.8)
                    .foregroundStyle(.white.opacity(0.34))
                    .padding(.bottom, DesignTokens.space8)
            }
            line(song.lyrics[0])
            activeLine
            line(song.lyrics[3])
        }
        .padding(.horizontal, DesignTokens.space24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.38))
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: DesignTokens.font13))
            .foregroundStyle(.white.opacity(0.34))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /// 中间行：逐字从灰变白（跟唱）；charProgress 1 时整行白（全屏歌词）
    private var activeLine: some View {
        let text = song.lyrics[2]
        let characters = Array(text)
        let lit = charProgress * Double(characters.count)
        return HStack(spacing: DesignTokens.space0) {
            ForEach(Array(characters.enumerated()), id: \.offset) { item in
                Text(String(item.element))
                    .font(.system(size: DesignTokens.font16, weight: .semibold))
                    .foregroundStyle(.white.opacity(characterColor(index: item.offset, lit: lit)))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func characterColor(index: Int, lit: Double) -> Double {
        if plainBlend > 0 {
            return 0.62 * plainBlend + 0.30 * (1 - plainBlend)
        }
        return Double(index) + 0.5 < lit ? 0.96 : 0.30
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

// MARK: - 歌词搜索页

/// 搜索页：搜索框（放大镜 + 逐字输入）+ 三条结果（第二条主题色选中）
struct DemoSearchPage: View {
    let song: DemoSong
    /// 已输入字数（0…3）
    let typed: Int
    /// 结果行整体出现进度
    let appear: Double
    let accentColor: Color

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let songs = DemoSong.all
            let start = songs.firstIndex { $0.id == song.id } ?? 0
            let rows = (0 ..< 3).map { songs[(start + $0) % songs.count] }
            let word = Array(song.lyrics[2].prefix(3))
            ZStack(alignment: .top) {
                field(width: w, word: word)

                VStack(spacing: DesignTokens.space6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { item in
                        let rowAppear = min(1, max(0, (appear - Double(item.offset) * 0.16) / 0.4))
                        row(song: item.element, selected: item.offset == 1, width: w, appear: rowAppear)
                    }
                }
                .padding(.horizontal, DesignTokens.space16)
                .position(x: w / 2, y: h * 0.64)
            }
            .frame(width: w, height: h)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.42))
        }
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
        .frame(width: width * 0.86, height: 36)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .strokeBorder(.white.opacity(0.10), lineWidth: 1)
        }
        .position(x: width / 2, y: 32)
    }

    private func row(song: DemoSong, selected: Bool, width: CGFloat, appear: Double) -> some View {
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
        .opacity(appear)
    }
}

// MARK: - 五个播放页演示

/// 播放页相关的手势演示（封面滑动 / 下拉收起 / 展开控制 / 全屏歌词 / 歌词搜索）
struct DemoPlayerScene: View {
    let kind: GuideDemoKind
    let phase: Double
    let accentColor: Color

    private var song: DemoSong { DemoSong.all[0] }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                switch kind {
                case .artworkSwipe:
                    artworkSwipe(size: proxy.size)
                case .pullClose:
                    pullClose(size: proxy.size)
                case .expandControls:
                    expandControls(size: proxy.size)
                case .openFullLyrics:
                    openFullLyrics(size: proxy.size)
                case .searchLyrics:
                    searchLyrics(size: proxy.size)
                default:
                    EmptyView()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    // MARK: 封面左右滑动切歌

    /// 3.5s 一循环走完四首（每首约 0.8s）：封面左滑出、下一首从右滑入，
    /// 标题 / 艺人 / 歌词 / 毛玻璃底色同时跟着换；chevron 按方向点亮。
    private func artworkSwipe(size: CGSize) -> some View {
        let songs = DemoSong.all
        let slot = phase * Double(songs.count)
        let index = Int(floor(slot)) % songs.count
        let local = slot - floor(slot)
        let slide = outQuint(ramp(local, 0.5, 0.96))
        let current = songs[index]
        let next = songs[(index + 1) % songs.count]
        let travel = size.width * 0.55
        return ZStack {
            DemoGlassBackdrop(song: current).opacity(1 - slide)
            DemoGlassBackdrop(song: next).opacity(slide)

            DemoCardSurface {
                ZStack {
                    DemoPlayerContent(song: current)
                        .offset(x: -CGFloat(slide) * travel)
                        .opacity(1 - slide)
                    DemoPlayerContent(song: next)
                        .offset(x: CGFloat(1 - slide) * travel)
                        .opacity(slide)
                }
                .frame(width: size.width, height: size.height)
            }

            Image(systemName: "chevron.left")
                .font(.system(size: DesignTokens.font22, weight: .light))
                .foregroundStyle(.white.opacity(0.15 + 0.65 * slide))
                .position(x: DesignTokens.space12, y: size.height / 2)
            Image(systemName: "chevron.right")
                .font(.system(size: DesignTokens.font22, weight: .light))
                .foregroundStyle(.white.opacity(0.15))
                .position(x: size.width - DesignTokens.space12, y: size.height / 2)
        }
    }

    // MARK: 下拉收起播放页

    /// 卡片整体下移缩小淡出（顶部下箭头提示方向），末段淡回起点。
    private func pullClose(size: CGSize) -> some View {
        let pull = outQuint(ramp(phase, 0.06, 0.56))
        let back = ease(ramp(phase, 0.9, 1.0))
        let cardOpacity = 1 - 0.92 * pull + 0.92 * back
        return ZStack {
            DemoGlassBackdrop(song: song)

            DemoCardSurface {
                DemoPlayerContent(song: song)
                    .frame(width: size.width, height: size.height)
            }
            .scaleEffect(CGFloat(1 - 0.16 * pull))
            .offset(y: CGFloat(pull) * size.height * 1.15)
            .opacity(cardOpacity)

            Image(systemName: "arrow.down")
                .font(.system(size: DesignTokens.font16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .position(x: size.width - DesignTokens.space16, y: DesignTokens.space16)
                .opacity(1 - pull)
        }
    }

    // MARK: 上滑展开更多控制

    /// 底部控制条上方长出面板（三个入口 + 指示点），展开时歌词淡下去。
    private func expandControls(size: CGSize) -> some View {
        let open = ease(ramp(phase, 0.10, 0.44)) * (1 - ease(ramp(phase, 0.72, 0.95)))
        let bar = size.height * 0.14
        let panel = size.height * 0.36
        return ZStack(alignment: .bottom) {
            DemoGlassBackdrop(song: song)

            DemoCardSurface {
                ZStack(alignment: .bottom) {
                    DemoPlayerContent(song: song)
                        .opacity(1 - 0.8 * open)
                        .frame(width: size.width, height: size.height)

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
                    .frame(width: size.width * 0.86, height: max(0, panel * open), alignment: .top)
                    .background(Color(hex: "16161C").opacity(0.9), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
                    .overlay {
                        RoundedRectangle(cornerRadius: DesignTokens.radius12)
                            .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))
                    .opacity(open)
                    .padding(.bottom, bar + DesignTokens.space8)

                    HStack(spacing: DesignTokens.space24) {
                        controlCircle(icon: "backward.fill", big: false)
                        controlCircle(icon: "play.fill", big: true)
                        controlCircle(icon: "forward.fill", big: false)
                    }
                    .padding(.bottom, DesignTokens.space8)
                }
                .frame(width: size.width, height: size.height)
            }
        }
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

    private func controlCircle(icon: String, big: Bool) -> some View {
        Circle()
            .fill(.white.opacity(big ? 0.16 : 0.08))
            .overlay {
                Image(systemName: icon)
                    .font(.system(size: big ? DesignTokens.font16 : DesignTokens.font13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: big ? 40 : 32, height: big ? 40 : 32)
            .overlay {
                Circle().strokeBorder(.white.opacity(0.09), lineWidth: 1)
            }
    }

    // MARK: 进入全屏歌词

    /// 小歌词窗点一下 → 卡片向左滑出 → 全屏歌词（大标题 + 居中三行）。
    /// 手指从右侧水平落到中间行，全程只有水平位移，没有上滑暗示。
    private func openFullLyrics(size: CGSize) -> some View {
        let approach = outQuint(ramp(phase, 0.06, 0.28))
        let tap = ramp(phase, 0.28, 0.40)
        let slide = outQuint(ramp(phase, 0.44, 0.78))
        let cardFade = ramp(phase, 0.88, 0.94)
        let reset = ramp(phase, 0.94, 1.0)
        let fingerX = size.width * (0.94 - 0.44 * CGFloat(approach))
        return ZStack {
            DemoFullLyricsPage(song: song)
                .opacity(slide * (1 - ramp(phase, 0.90, 0.98)))

            DemoCardSurface {
                DemoPlayerContent(song: song, highlight: tap)
                    .frame(width: size.width, height: size.height)
            }
            .offset(x: -CGFloat(slide) * size.width * 1.05)
            .opacity(phase < 0.9 ? 1 - cardFade : reset)

            DemoFinger(tap: tap)
                .position(x: fingerX, y: size.height * 0.775)
                .opacity(ramp(phase, 0.04, 0.12) * (1 - ramp(phase, 0.42, 0.50)))

            Image(systemName: "chevron.left")
                .font(.system(size: DesignTokens.font18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .position(x: DesignTokens.space12, y: size.height / 2)
                .opacity(ease(ramp(phase, 0.42, 0.54)) * (1 - ramp(phase, 0.78, 0.9)))
        }
    }

    // MARK: 歌词搜索

    /// 卡片向右滑出 → 搜索页（搜索框逐字输入）→ 三条结果依次淡入，第二条主题色选中。
    private func searchLyrics(size: CGSize) -> some View {
        let slide = outQuint(ramp(phase, 0.08, 0.34))
        let typed = min(3, Int(floor(ramp(phase, 0.36, 0.60) * 3.001)))
        let results = ramp(phase, 0.60, 0.80)
        let fade = 1 - ramp(phase, 0.90, 0.97)
        return ZStack {
            DemoSearchPage(song: song, typed: typed, appear: results, accentColor: accentColor)
                .opacity(slide * (1 - ramp(phase, 0.92, 0.99)))

            DemoCardSurface {
                DemoPlayerContent(song: song)
                    .frame(width: size.width, height: size.height)
            }
            .offset(x: CGFloat(slide) * size.width * 1.05)
            .opacity(fade)

            Image(systemName: "chevron.right")
                .font(.system(size: DesignTokens.font18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .position(x: size.width - DesignTokens.space12, y: size.height / 2)
                .opacity(ease(ramp(phase, 0.06, 0.18)) * (1 - 0.6 * ramp(phase, 0.34, 0.48)))
        }
    }
}

// MARK: - 毛玻璃底

/// 演示卡的毛玻璃底：封面拉伸填满 → 模糊 18 + 饱和度 1.6 → 黑 0.34。
/// 换歌时整层交叉淡入（0.45s），不硬切；卡片本身再叠 .ultraThinMaterial。
struct DemoGlassBackdrop: View {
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
            .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
    }
}
