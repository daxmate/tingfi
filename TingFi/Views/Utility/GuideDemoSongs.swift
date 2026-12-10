//
//  GuideDemoSongs.swift
//  TingFi
//
// target: ios-only（帮助详情页演示用的虚构曲目；Mac 设置页不含帮助目录）
//
//  四首虚构曲目 + 歌词 + 封面配色：只出现在帮助演示里，不进曲库、不进本地化目录。
//  歌词只有一份（lyrics），跟唱层逐行命中与全屏歌词都读 lyricLines 这个别名，
//  不允许在别处再写第二份数组。封面绘制在 GuideDemoArtwork。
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
    /// 歌词行（跟唱层逐行命中与全屏歌词共用这一份；不另写第二份数组）
    var lyricLines: [String] { lyrics }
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
        case .expandControls, .orderModes, .searchLyrics: all[1]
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
