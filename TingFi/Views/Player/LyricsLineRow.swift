//
//  LyricsLineRow.swift
//  TingFi
//
// target: ios-only（歌词行展示层：真机 LyricsView 与帮助页演示共用；Mac 侧为 MacLyricsView）
//
//  2026-12-11 从 LyricsView+LyricsContent.swift 的 lyricLineView 原样搬出「长什么样」：
//  距离分级的字号 / 前景色 / 整行透明度 / 缩放入场、译文与罗马音两行、逐字高亮、AB 端点小圆点。
//  真机壳只留滚动、自动居中、测量、点按与 id；演示用 LyricsLinesDisplay 摆若干静态行。
//
//  样式表 LyricsLineStyle 是搬家前那几条 if 阈值链的唯一实现（数值原样，一个都不许调）；
//  颜色 / 透明度依旧由 LyricsLineEmphasis 给（不在这里另写第二份）。
//

import SwiftUI

// MARK: - 样式表（纯函数）

enum LyricsLineStyle {
    /// 主行字体：跟唱整屏等大（当前句略大加粗）；阅读态 = 正常大小那一档；普通模式按距离分级
    static func font(isActive: Bool, distance: Int, reading: Bool, karaokeOn: Bool) -> Font {
        if karaokeOn {
            return .system(size: isActive ? DesignTokens.font22 : DesignTokens.font19, weight: isActive ? .bold : .regular)
        }
        if reading {
            return .system(size: DesignTokens.font19, weight: isActive ? .bold : .semibold)
        }
        if isActive {
            return .system(size: DesignTokens.font26, weight: .bold)
        } else if distance <= 1 {
            return .system(size: DesignTokens.font19, weight: .semibold)
        } else {
            return .system(size: DesignTokens.font16, weight: .medium)
        }
    }

    /// 距离分级的唯一实现（见 LyricsLineEmphasis）
    static func emphasis(distance: Int, isActive: Bool, reading: Bool, karaokeOn: Bool) -> LyricsLineEmphasis.Style {
        LyricsLineEmphasis.evaluate(
            distance: distance,
            isActive: isActive,
            isReading: reading,
            karaokeOn: karaokeOn
        )
    }

    /// 原文颜色：当前句主题色，其余按档位淡出
    static func textColor(distance: Int, isActive: Bool, reading: Bool, karaokeOn: Bool, accentColor: Color) -> Color {
        let style = emphasis(distance: distance, isActive: isActive, reading: reading, karaokeOn: karaokeOn)
        return style.role == .accent ? accentColor : .primary.opacity(style.opacity)
    }

    /// 整行透明度
    static func rowOpacity(distance: Int, isActive: Bool, reading: Bool, karaokeOn: Bool) -> Double {
        emphasis(distance: distance, isActive: isActive, reading: reading, karaokeOn: karaokeOn).rowOpacity
    }

    /// 入场缩放：跟唱 / 阅读态不缩放；普通模式当前句 1.02、邻句 0.97、更远 0.94
    static func rowScale(isActive: Bool, distance: Int, reading: Bool, karaokeOn: Bool) -> CGFloat {
        if karaokeOn || reading { return 1.0 }
        if isActive { return 1.02 }
        return distance <= 1 ? 0.97 : 0.94
    }

    /// 译文字号
    static func translationFontSize(isActive: Bool, distance: Int, reading: Bool, karaokeOn: Bool) -> CGFloat {
        if karaokeOn {
            return isActive ? 16 : 14 // 跟唱：全部可见，当前句翻译略大
        }
        if reading {
            return 14 // 阅读态：正常大小 = 高亮行下一行那档
        }
        if isActive {
            return 16
        } else if distance <= 1 {
            return 14
        } else {
            return 13
        }
    }

    /// 译文字色
    static func translationColor(
        distance: Int,
        isActive: Bool,
        reading: Bool,
        karaokeOn: Bool,
        accentColor: Color
    ) -> Color {
        if karaokeOn {
            return isActive ? accentColor.opacity(0.95) : .secondary.opacity(0.7)
        }
        if reading {
            return .secondary // 阅读态：译文全亮，不再叠加 opacity
        }
        if isActive {
            return accentColor.opacity(0.95)
        } else if distance <= 1 {
            return .secondary.opacity(0.85)
        } else if distance <= 2 {
            return .secondary.opacity(0.5)
        } else {
            return .secondary.opacity(0.25)
        }
    }

    /// 罗马音字号：复用译文阶梯，整体小一档
    static func romanFontSize(isActive: Bool, distance: Int, reading: Bool, karaokeOn: Bool) -> CGFloat {
        max(11, translationFontSize(isActive: isActive, distance: distance, reading: reading, karaokeOn: karaokeOn) - 2)
    }

    /// 罗马音颜色：复用译文颜色，再淡一档（阅读态同样全亮）
    static func romanColor(
        distance: Int,
        isActive: Bool,
        reading: Bool,
        karaokeOn: Bool,
        accentColor: Color
    ) -> Color {
        if reading { return .secondary }
        return translationColor(
            distance: distance,
            isActive: isActive,
            reading: false,
            karaokeOn: karaokeOn,
            accentColor: accentColor
        ).opacity(0.85)
    }
}

// MARK: - 单行

/// 一行同步歌词的完整视觉（不含 id / 手势 / 居中测量 —— 那些留在真机壳里）。
/// 真机与演示喂同一组参数（isActive / distance / karaokeOn / reading / time），版式只此一份。
struct LyricsLineRow: View {
    let line: LyricsLine
    let isActive: Bool
    /// 与当前句的行距（无当前句时调用方传 99）
    let distance: Int
    /// 跟唱模式（整屏等大、无距离分级）
    var karaokeOn = false
    /// 阅读态（普通模式手动滚动后；关距离分级、不缩放）
    var reading = false
    /// 歌词轴时间（逐字点亮；与行级高亮同一条轴，调用方已扣偏移）
    var time: TimeInterval = 0
    /// 是否渲染罗马音（真机读 DeleteSettings.lyricShowRoman）
    var showRoman = true
    /// AB 循环区间（仅跟唱模式下给端点行加小圆点）
    var abLoop: ABLoopState?
    /// 行序号（与 abLoop 的 a / b 比对）
    var index = 0

    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        let lineFont = LyricsLineStyle.font(
            isActive: isActive,
            distance: distance,
            reading: reading,
            karaokeOn: karaokeOn
        )
        VStack(spacing: DesignTokens.space4) {
            // 逐字高亮：只给 active 行且该行有逐字时间时启用；其余行走普通 Text。
            // 跟唱 / 普通模式同一路径（不按 karaokeOn 分叉）；字号 / 字重 / 行高不变，只有原文填充色按时间推进。
            Group {
                if isActive, let timings = line.charTimings, !timings.isEmpty {
                    LyricKaraokeText(
                        text: line.displayText,
                        timings: timings,
                        time: time,
                        font: lineFont,
                        baseColor: accentColor.opacity(LyricKaraokeText.unfilledOpacity),
                        accentColor: accentColor
                    )
                } else {
                    Text(line.displayText)
                        .foregroundColor(
                            LyricsLineStyle.textColor(
                                distance: distance,
                                isActive: isActive,
                                reading: reading,
                                karaokeOn: karaokeOn,
                                accentColor: accentColor
                            )
                        )
                }
            }
            .font(lineFont)
            .fontWeight(isActive ? .bold : .semibold)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .shadow(
                color: isActive ? accentColor.opacity(0.5) : .clear,
                radius: isActive ? 20 : 0,
                x: 0,
                y: 0
            )

            // 罗马音（网易云 romalrc；仅日语等有数据的曲目非空）—— 原文下、译文上，比译文小一档
            if showRoman, let roman = line.displayRoman, !roman.isEmpty {
                Text(roman)
                    .font(.system(
                        size: LyricsLineStyle.romanFontSize(
                            isActive: isActive,
                            distance: distance,
                            reading: reading,
                            karaokeOn: karaokeOn
                        ),
                        weight: .regular
                    ))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundColor(
                        LyricsLineStyle.romanColor(
                            distance: distance,
                            isActive: isActive,
                            reading: reading,
                            karaokeOn: karaokeOn,
                            accentColor: accentColor
                        )
                    )
                    .multilineTextAlignment(.center)
            }

            if let translation = line.displayTranslation, !translation.isEmpty {
                Text(translation)
                    .font(.system(
                        size: LyricsLineStyle.translationFontSize(
                            isActive: isActive,
                            distance: distance,
                            reading: reading,
                            karaokeOn: karaokeOn
                        ),
                        weight: .regular
                    ))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundColor(
                        LyricsLineStyle.translationColor(
                            distance: distance,
                            isActive: isActive,
                            reading: reading,
                            karaokeOn: karaokeOn,
                            accentColor: accentColor
                        )
                    )
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DesignTokens.space32)
        // 垂直 padding 在动画修饰符内层 → 随切句动画逐帧插值（视觉要求：行高平滑变化）。
        .padding(.vertical, LyricsCenterMetrics.verticalPadding(
            emphasis: isActive ? 1.0 : 0.66,
            karaoke: karaokeOn
        ))
        .scaleEffect(
            LyricsLineStyle.rowScale(isActive: isActive, distance: distance, reading: reading, karaokeOn: karaokeOn),
            anchor: .center
        )
        .opacity(
            LyricsLineStyle.rowOpacity(distance: distance, isActive: isActive, reading: reading, karaokeOn: karaokeOn)
        )
        .animation(
            .interpolatingSpring(
                mass: 0.5,
                stiffness: 200,
                damping: 20,
                initialVelocity: 0
            ),
            value: isActive
        )
        // AB 激活时端点行加 accentColor 小圆点（桌面 AB 区间高亮的 iOS 简化）
        .overlay(alignment: .trailing) {
            if let ab = abLoop, karaokeOn, index == ab.a || index == ab.b {
                Circle()
                    .fill(accentColor)
                    .frame(width: 7, height: 7)
                    .padding(.trailing, DesignTokens.space24)
            }
        }
    }
}

// MARK: - 静态行列表（演示用；真机滚动视图不走这里）

/// 不带滚动 / 自动跟随的歌词行列表：帮助页演示按固定行数摆静态行，滚动与跟随算法全留在真机壳。
struct LyricsLinesDisplay: View {
    let lines: [LyricsLine]
    /// 当前句；nil = 没有高亮行（全部按最远档）
    var activeIndex: Int?
    var karaokeOn = false
    var reading = false
    var time: TimeInterval = 0
    var showRoman = true
    var abLoop: ABLoopState?
    /// 演示用区间底色；真机不传（真机 AB 只有端点小圆点）
    var emphasisRange: ClosedRange<Int>?

    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                LyricsLineRow(
                    line: line,
                    isActive: activeIndex == index,
                    distance: activeIndex.map { abs(index - $0) } ?? 99,
                    karaokeOn: karaokeOn,
                    reading: reading,
                    time: time,
                    showRoman: showRoman,
                    abLoop: abLoop,
                    index: index
                )
                .background(alignment: .center) {
                    if karaokeOn, let range = emphasisRange, range.contains(index) {
                        RoundedRectangle(cornerRadius: DesignTokens.radius12)
                            .fill(accentColor.opacity(0.16))
                            .padding(.horizontal, DesignTokens.space24)
                    }
                }
            }
        }
    }
}
