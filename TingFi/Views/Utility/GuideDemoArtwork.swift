//
//  GuideDemoArtwork.swift
//  TingFi
//
// target: ios-only（帮助详情页手势演示的封面与毛玻璃底；Mac 设置页不含帮助目录）
//
//  演示用**虚构曲目**与封面：只出现在帮助演示里，不进曲库、不进本地化目录，也不新增图片资源。
//  封面用 SwiftUI 原生渐变 / 路径按 512pt 设计坐标绘制（参照拍板的 HTML 原型），
//  GeometryReader 按比例换算 ⇒ 任意尺寸都锐利；右下角压英文标题 + 艺人名（白 65%）。
//

import SwiftUI

// MARK: - 演示曲目（虚构内容，不进本地化目录）

/// 帮助演示用曲目。四首、歌词、艺人名**都是虚构内容**，只服务于演示卡，不进 Localizable。
struct DemoSong: Identifiable {
    let id: String
    let title: String
    let artist: String
    let duration: String
    /// 五句歌词（0…4）；播放页小歌词窗取 0 / 2 / 3
    let lyrics: [String]
    /// 封面右下角的英文标题
    let englishTitle: String
    let style: DemoCoverStyle
    let palette: DemoPalette
}

/// 封面配色（每个风格一套，绘制函数只读这里）
struct DemoPalette {
    /// 天空 / 底色的自上而下渐层
    let sky: [Color]
    /// 主光晕（洋红 / 霓虹 / 暖阳 / 余烬）
    let haze: Color
    /// 强调色（光斑、雨丝反光）
    let hot: Color
    /// 对位色（青 / 紫）
    let cool: Color
    /// 近景剪影 / 水面底色
    let deep: Color
}

/// 四种封面风格（每种一套几何画法）
enum DemoCoverStyle {
    case midnightRoute
    case neonRain
    case coastalMechanic
    case mistClearing
}

extension DemoSong {
    /// 每条演示挑一首封面（只有 `.artworkSwipe` 会在循环里走遍四首）
    static func forKind(_ kind: GuideDemoKind) -> DemoSong {
        switch kind {
        case .pullClose: all[3]
        case .expandControls, .searchLyrics: all[1]
        case .openFullLyrics: all[2]
        default: all[0]
        }
    }

    /// 演示曲库（顺序即滑动演示的循环顺序）
    static let all: [DemoSong] = [
        DemoSong(
            id: "midnight",
            title: "午夜航线",
            artist: "林间电台",
            duration: "3:52",
            lyrics: [
                "我把城市折叠成一张纸",
                "塞进你未关的舷窗",
                "午夜航线没有终点",
                "只有云在慢慢变亮",
                "你别急着说晚安",
            ],
            englishTitle: "MIDNIGHT ROUTE",
            style: .midnightRoute,
            palette: DemoPalette(
                sky: [Color(hex: "05030C"), Color(hex: "160A2B"), Color(hex: "39104E"), Color(hex: "5B1660")],
                haze: Color(hex: "FF8AE0"),
                hot: Color(hex: "FF5FC4"),
                cool: Color(hex: "7A2CFF"),
                deep: Color(hex: "05030C")
            )
        ),
        DemoSong(
            id: "neon",
            title: "霓虹雨",
            artist: "低压槽",
            duration: "4:16",
            lyrics: [
                "雨把霓虹泡得很软",
                "你在便利店门口数硬币",
                "玻璃上写满没发出去的句子",
                "我数着红灯等一个借口",
                "整条街都在替我犹豫",
            ],
            englishTitle: "NEON RAIN",
            style: .neonRain,
            palette: DemoPalette(
                sky: [Color(hex: "04050C"), Color(hex: "0A0F2C"), Color(hex: "12081F")],
                haze: Color(hex: "FF7AD0"),
                hot: Color(hex: "FF2F7B"),
                cool: Color(hex: "25E6FF"),
                deep: Color(hex: "000000")
            )
        ),
        DemoSong(
            id: "coastal",
            title: "海边的机械师",
            artist: "苏日木",
            duration: "5:08",
            lyrics: [
                "我修好了旧收音机",
                "它只肯播你的呼吸",
                "海风把螺丝拧松了一点",
                "潮水把昨天退到脚边",
                "我等你把名字念给我听",
            ],
            englishTitle: "COASTAL MECHANIC",
            style: .coastalMechanic,
            palette: DemoPalette(
                sky: [Color(hex: "02121A"), Color(hex: "0A3B47"), Color(hex: "14676D"), Color(hex: "0C4B55")],
                haze: Color(hex: "FFC074"),
                hot: Color(hex: "FF8A3D"),
                cool: Color(hex: "A9F0E8"),
                deep: Color(hex: "04202B")
            )
        ),
        DemoSong(
            id: "mist",
            title: "山雾散场",
            artist: "北岭四重奏",
            duration: "6:21",
            lyrics: [
                "雾散的时候你没回头",
                "山路把声音还给了石头",
                "我把最后一句话留在了山顶",
                "风从背后推了我一下",
                "原来散场是没有声音的",
            ],
            englishTitle: "MIST CLEARING",
            style: .mistClearing,
            palette: DemoPalette(
                sky: [Color(hex: "1A1210"), Color(hex: "38261E"), Color(hex: "6A4832"), Color(hex: "1E1613")],
                haze: Color(hex: "FF9A4D"),
                hot: Color(hex: "FFE3BC"),
                cool: Color(hex: "F6DFC6"),
                deep: Color(hex: "0A0706")
            )
        ),
    ]
}

// MARK: - 封面绘制

/// 按 512pt 设计坐标绘制的封面（side = 实际边长，比例换算）
struct DemoCoverArt: View {
    let song: DemoSong
    /// 小尺寸缩略图（搜索结果行）不画右下角版式——字会糊成一团
    var showsCaption = true

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                sky(side: side)
                scene(side: side)
                if showsCaption {
                    caption(side: side)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }

    private func sky(side: CGFloat) -> some View {
        let colors = song.palette.sky
        let last = max(colors.count - 1, 1)
        let stops = colors.enumerated().map { index, color in
            Gradient.Stop(color: color, location: CGFloat(index) / CGFloat(last))
        }
        return Rectangle()
            .fill(LinearGradient(gradient: Gradient(stops: stops), startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder
    private func scene(side: CGFloat) -> some View {
        switch song.style {
        case .midnightRoute: midnightScene(side: side)
        case .neonRain: neonScene(side: side)
        case .coastalMechanic: coastalScene(side: side)
        case .mistClearing: mistScene(side: side)
        }
    }

    /// 右下角版式：英文标题 + 艺人名，白色 65%
    private func caption(side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: side * 0.012) {
            Text(song.englishTitle)
                .font(.system(size: side * 0.038, weight: .medium))
                .kerning(side * 0.009)
            Text(song.artist)
                .font(.system(size: side * 0.027, weight: .regular))
                .kerning(side * 0.004)
        }
        .foregroundStyle(.white.opacity(0.65))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, side * 0.07)
        .padding(.bottom, side * 0.065)
    }

    // MARK: 午夜航线

    private func midnightScene(side: CGFloat) -> some View {
        let p = song.palette
        let lights: [(CGFloat, CGFloat, CGFloat)] = [
            (0.143, 0.783, 0.0035), (0.21, 0.81, 0.0026), (0.297, 0.77, 0.0042),
            (0.387, 0.82, 0.003), (0.5, 0.79, 0.0035), (0.603, 0.827, 0.0028),
            (0.69, 0.78, 0.0038), (0.79, 0.817, 0.0031), (0.89, 0.787, 0.0035),
        ]
        let stars: [(CGFloat, CGFloat, CGFloat)] = [
            (0.15, 0.2, 0.0019), (0.367, 0.143, 0.0016), (0.7, 0.237, 0.0021),
            (0.867, 0.153, 0.0016), (0.55, 0.283, 0.0014),
        ]
        return ZStack {
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [p.haze.opacity(0.5), p.haze.opacity(0.16), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: side * 0.36
                    )
                )
                .frame(width: side * 1.27, height: side * 0.53)
                .position(x: side * 0.5, y: side * 0.8)

            Group {
                Ellipse()
                    .fill(p.hot.opacity(0.22))
                    .frame(width: side * 0.5, height: side * 0.1)
                    .position(x: side * 0.22, y: side * 0.753)
                Ellipse()
                    .fill(p.cool.opacity(0.22))
                    .frame(width: side * 0.567, height: side * 0.087)
                    .position(x: side * 0.783, y: side * 0.783)
                Ellipse()
                    .fill(Color(hex: "2A0F4A").opacity(0.8))
                    .frame(width: side * 0.8, height: side * 0.2)
                    .position(x: side * 0.5, y: side * 0.25)
            }
            .blur(radius: side * 0.043)

            ForEach(Array(lights.enumerated()), id: \.offset) { item in
                Circle()
                    .fill(Color(hex: "FFD9F3").opacity(0.8))
                    .frame(width: side * item.element.2 * 2, height: side * item.element.2 * 2)
                    .position(x: side * item.element.0, y: side * item.element.1)
            }

            ForEach(Array(stars.enumerated()), id: \.offset) { item in
                Circle()
                    .fill(.white.opacity(0.5))
                    .frame(width: side * item.element.2 * 2, height: side * item.element.2 * 2)
                    .position(x: side * item.element.0, y: side * item.element.1)
            }

            // 航迹：一条模糊的白色光带
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.clear, Color(hex: "FFE6F8").opacity(0.7), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: side * 0.93, height: side * 0.004)
                .rotationEffect(.degrees(-9))
                .position(x: side * 0.5, y: side * 0.4)
                .blur(radius: side * 0.022)

            // 虚线航线
            Path { path in
                path.move(to: CGPoint(x: side * 0.077, y: side * 0.443))
                path.addCurve(
                    to: CGPoint(x: side * 0.927, y: side * 0.283),
                    control1: CGPoint(x: side * 0.327, y: side * 0.35),
                    control2: CGPoint(x: side * 0.673, y: side * 0.33)
                )
            }
            .stroke(
                .white.opacity(0.16),
                style: StrokeStyle(lineWidth: side * 0.0023, dash: [side * 0.01, side * 0.021])
            )

            plane(side: side)
                .fill(.white.opacity(0.9))
                .position(x: side * 0.925, y: side * 0.281)
        }
    }

    private func plane(side: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: -side * 0.026, y: 0))
            path.addLine(to: CGPoint(x: side * 0.014, y: -side * 0.02))
            path.addLine(to: CGPoint(x: -side * 0.002, y: side * 0.004))
            path.addLine(to: CGPoint(x: side * 0.008, y: side * 0.02))
            path.addLine(to: CGPoint(x: -side * 0.014, y: side * 0.006))
            path.closeSubpath()
        }
    }

    // MARK: 霓虹雨

    private func neonScene(side: CGFloat) -> some View {
        let p = song.palette
        return ZStack {
            Group {
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, p.hot.opacity(0.95), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: side * 1.47, height: side * 0.05)
                    .position(x: side * 0.5, y: side * 0.317)
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, p.cool.opacity(0.8), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: side * 1.47, height: side * 0.027)
                    .position(x: side * 0.5, y: side * 0.44)
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, p.hot.opacity(0.65), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: side * 1.47, height: side * 0.037)
                    .position(x: side * 0.5, y: side * 0.585)
                Circle()
                    .fill(p.hot.opacity(0.34))
                    .frame(width: side * 0.187, height: side * 0.187)
                    .position(x: side * 0.187, y: side * 0.717)
                Circle()
                    .fill(p.cool.opacity(0.26))
                    .frame(width: side * 0.22, height: side * 0.22)
                    .position(x: side * 0.82, y: side * 0.25)
            }
            .rotationEffect(.degrees(-16))
            .blur(radius: side * 0.027)

            // 雨丝
            Path { path in
                for index in 0 ..< 24 {
                    let x = side * (0.017 + 0.0417 * CGFloat(index))
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x - side * 0.117, y: side))
                }
            }
            .stroke(.white.opacity(0.12), lineWidth: side * 0.0017)

            // 湿地面
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [p.hot.opacity(0), p.cool.opacity(0.08), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: side, height: side * 0.347)
                .position(x: side * 0.5, y: side * 0.826)

            // 地面反光条纹
            Path { path in
                for index in 0 ..< 8 {
                    let x = side * (0.06 + 0.12 * CGFloat(index))
                    path.move(to: CGPoint(x: x, y: side * 0.683))
                    path.addLine(to: CGPoint(x: x + side * 0.043, y: side))
                }
            }
            .stroke(Color(hex: "FF9ED8").opacity(0.2), lineWidth: side * 0.0033)
            .blur(radius: side * 0.012)
        }
    }

    // MARK: 海边的机械师

    private func coastalScene(side: CGFloat) -> some View {
        let p = song.palette
        return ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [p.hot.opacity(1), p.haze.opacity(0.8), p.hot.opacity(0)],
                        center: .center,
                        startRadius: 0,
                        endRadius: side * 0.27
                    )
                )
                .frame(width: side * 0.53, height: side * 0.53)
                .position(x: side * 0.643, y: side * 0.487)
                .blur(radius: side * 0.05)

            // 海面
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "12787E"), Color(hex: "0A4D58"), p.deep],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: side, height: side * 0.407)
                .position(x: side * 0.5, y: side * 0.797)

            // 夕阳倒影
            Group {
                Ellipse()
                    .fill(Color(hex: "FFD39A").opacity(0.5))
                    .frame(width: side * 0.32, height: side * 0.033)
                    .position(x: side * 0.643, y: side * 0.62)
                Ellipse()
                    .fill(Color(hex: "FFD39A").opacity(0.3))
                    .frame(width: side * 0.2, height: side * 0.02)
                    .position(x: side * 0.643, y: side * 0.67)
                Ellipse()
                    .fill(Color(hex: "FFE3BB").opacity(0.16))
                    .frame(width: side * 0.4, height: side * 0.017)
                    .position(x: side * 0.643, y: side * 0.727)
            }
            .blur(radius: side * 0.013)

            // 波纹
            Path { path in
                for index in 0 ..< 16 {
                    let y = side * (0.62 + 0.0267 * CGFloat(index))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: side, y: y + side * 0.005))
                }
            }
            .stroke(p.cool.opacity(0.14), lineWidth: side * 0.0027)

            // 远处礁石剪影
            Path { path in
                path.move(to: CGPoint(x: 0, y: side * 0.61))
                path.addQuadCurve(
                    to: CGPoint(x: side * 0.217, y: side * 0.63),
                    control: CGPoint(x: side * 0.117, y: side * 0.583)
                )
                path.addQuadCurve(
                    to: CGPoint(x: 0, y: side * 0.643),
                    control: CGPoint(x: side * 0.05, y: side * 0.65)
                )
                path.closeSubpath()
            }
            .fill(Color(hex: "03161D").opacity(0.8))
            .blur(radius: side * 0.013)

            Path { path in
                path.move(to: CGPoint(x: side, y: side * 0.62))
                path.addQuadCurve(
                    to: CGPoint(x: side * 0.767, y: side * 0.63),
                    control: CGPoint(x: side * 0.867, y: side * 0.6)
                )
                path.addQuadCurve(
                    to: CGPoint(x: side, y: side * 0.653),
                    control: CGPoint(x: side * 0.95, y: side * 0.647)
                )
                path.closeSubpath()
            }
            .fill(Color(hex: "03161D").opacity(0.8))
            .blur(radius: side * 0.013)

            // 浪花
            Group {
                Ellipse()
                    .fill(.white.opacity(0.1))
                    .frame(width: side * 0.287, height: side * 0.01)
                    .position(x: side * 0.25, y: side * 0.81)
                Ellipse()
                    .fill(.white.opacity(0.1))
                    .frame(width: side * 0.4, height: side * 0.011)
                    .position(x: side * 0.6, y: side * 0.873)
                Ellipse()
                    .fill(.white.opacity(0.1))
                    .frame(width: side * 0.32, height: side * 0.011)
                    .position(x: side * 0.867, y: side * 0.943)
            }
        }
    }

    // MARK: 山雾散场

    private func mistScene(side: CGFloat) -> some View {
        let p = song.palette
        return ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [p.hot.opacity(0.95), p.haze.opacity(0.5), p.haze.opacity(0)],
                        center: .center,
                        startRadius: 0,
                        endRadius: side * 0.33
                    )
                )
                .frame(width: side * 0.67, height: side * 0.67)
                .position(x: side * 0.5, y: side * 0.493)

            Circle()
                .fill(Color(hex: "FFE9C9").opacity(0.9))
                .frame(width: side * 0.1, height: side * 0.1)
                .position(x: side * 0.5, y: side * 0.493)
                .blur(radius: side * 0.015)

            // 远山（大模糊 → 雾里）
            mountain(
                side: side,
                points: [(0, 0.587), (0.2, 0.5), (0.357, 0.57), (0.5, 0.493), (0.653, 0.573), (0.82, 0.503), (1, 0.58)]
            )
            .fill(Color(hex: "2B1E18").opacity(0.5))
            .blur(radius: side * 0.077)

            // 雾带
            Group {
                Rectangle()
                    .fill(p.cool.opacity(0.12))
                    .frame(width: side, height: side * 0.077)
                    .position(x: side * 0.5, y: side * 0.593)
                Rectangle()
                    .fill(p.cool.opacity(0.08))
                    .frame(width: side, height: side * 0.043)
                    .position(x: side * 0.5, y: side * 0.653)
            }
            .blur(radius: side * 0.043)

            // 中山
            mountain(
                side: side,
                points: [(0, 0.72), (0.16, 0.63), (0.32, 0.71), (0.453, 0.617), (0.62, 0.713), (0.79, 0.633), (1, 0.717)]
            )
            .fill(Color(hex: "1B1311").opacity(0.82))
            .blur(radius: side * 0.015)

            // 近景山脊
            mountain(
                side: side,
                points: [(0, 0.853), (0.233, 0.76), (0.437, 0.847), (0.62, 0.753), (0.803, 0.85), (1, 0.77)]
            )
            .fill(p.deep)

            // 飞鸟
            Path { path in
                path.move(to: CGPoint(x: side * 0.707, y: side * 0.357))
                path.addQuadCurve(
                    to: CGPoint(x: side * 0.743, y: side * 0.357),
                    control: CGPoint(x: side * 0.725, y: side * 0.342)
                )
                path.move(to: CGPoint(x: side * 0.753, y: side * 0.33))
                path.addQuadCurve(
                    to: CGPoint(x: side * 0.783, y: side * 0.33),
                    control: CGPoint(x: side * 0.768, y: side * 0.318)
                )
                path.move(to: CGPoint(x: side * 0.653, y: side * 0.393))
                path.addQuadCurve(
                    to: CGPoint(x: side * 0.68, y: side * 0.393),
                    control: CGPoint(x: side * 0.667, y: side * 0.383)
                )
            }
            .stroke(p.deep.opacity(0.7), lineWidth: side * 0.0043)
            .blur(radius: side * 0.015)
        }
    }

    /// 山脊路径：points 为归一化 (x, y)，末点落到画布底边闭合
    private func mountain(side: CGFloat, points: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: CGPoint(x: side * first.0, y: side * first.1))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: side * point.0, y: side * point.1))
            }
            path.addLine(to: CGPoint(x: side, y: side))
            path.addLine(to: CGPoint(x: 0, y: side))
            path.closeSubpath()
        }
    }
}
