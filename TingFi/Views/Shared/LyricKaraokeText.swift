//
//  LyricKaraokeText.swift
//  TingFi
//
//  卡拉OK逐字高亮的共享文本视图（iOS + macOS）。
//  粒度复用对齐层的逐字时间：中文 / 日文 / 韩文按字，拉丁等按词（整词同时点亮）。
//
//  v1 = 「按字跳变」：沿用播放页已有的 0.25s currentTime 刷新，不新开定时器；
//  当前行只在填充字数变化时才重建 AttributedString（EquatableView 短路，
//  播放 tick 每拍重算 body 不会重复上色）。
//
//  序号空间：timings 的顺序 = 有效字符序号，显示串先用 meaningfulOffsets 映射；
//  两者数量不一致直接退回普通 Text —— 宁可不高亮，也不猜位置。
//
//  样式红线：只改前景色，不加任何 font / kern / baseline 属性，字号与行高与普通
//  Text 完全一致（不触发歌词滚动重锚）。
//
//  target: 双端共享（iOS + TingFiMac，见 pbxproj Mac 白名单）
//

import SwiftUI

struct LyricKaraokeText: View {
    /// 未唱到的字用的底色透明度（相对 accentColor）：与已唱部分拉开对比，又不脱离主题色。
    static let unfilledOpacity: Double = 0.35

    /// 显示文本（调用方传 `LyricsLine.displayText`，与 meaningfulOffsets 同口径）。
    let text: String
    /// 该行的逐字时间；nil / 空 = 不逐字（非 active 行必须传 nil，走普通 Text，不构建 AttributedString）。
    let timings: [LyricCharTiming]?
    /// 播放时间（与行级高亮同一条轴：iOS = LyricsView.lyricTime（音频时间 − 生效偏移）；
    /// macOS = currentTime − lyricOffset）。调用方只传已换算好的值，本视图不再二次扣减。
    let time: TimeInterval
    /// 字体；nil = 由外层修饰器提供（macOS 行强调是 Animatable 的逐帧插值字体，不能在这里定死）。
    var font: Font?
    /// 未唱到的字的颜色。
    let baseColor: Color
    /// 已唱到的字的颜色。
    let accentColor: Color
    /// false = 完全等价于普通 Text（不做任何逐字处理）。
    var enabled = true

    var body: some View {
        if let fill = resolvedFill {
            LyricKaraokeFillText(
                text: text,
                offsets: fill.offsets,
                filledCount: fill.count,
                font: font,
                baseColor: baseColor,
                accentColor: accentColor
            )
            .equatable()
        } else if enabled {
            // fail-safe：timings 与显示串对不上 / 空 timings → 普通 Text，保持行级高亮原样。
            Text(text)
                .modifier(LyricKaraokeFont(font: font))
                .foregroundColor(accentColor)
        } else {
            Text(text)
                .modifier(LyricKaraokeFont(font: font))
        }
    }

    /// 已解析出的填充进度：offsets = 有效字符序号 → 显示字符下标。
    private struct Fill {
        let offsets: [Int]
        let count: Int
    }

    private var resolvedFill: Fill? {
        guard enabled, let timings, !timings.isEmpty else { return nil }
        let offsets = LyricAlignmentTextNormalizer.meaningfulOffsets(in: text)
        guard offsets.count == timings.count else { return nil }
        guard let count = LyricKaraokeProgress.filledCount(time: time, timings: timings) else { return nil }
        return Fill(offsets: offsets, count: count)
    }
}

// MARK: - 逐字上色（唯一构建 AttributedString 的地方）

/// 按填充字数给显示串上色。`Equatable` + `.equatable()`：只有填充字数 / 文本 / 颜色
/// 真正变化才重算 body —— 播放 tick 每 0.25s 触发一次外层求值，但字数不变时这里被短路。
private struct LyricKaraokeFillText: View, @MainActor Equatable {
    let text: String
    let offsets: [Int]
    let filledCount: Int
    let font: Font?
    let baseColor: Color
    let accentColor: Color

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.filledCount == rhs.filledCount
            && lhs.text == rhs.text
            && lhs.offsets == rhs.offsets
            && lhs.font == rhs.font
            && lhs.baseColor == rhs.baseColor
            && lhs.accentColor == rhs.accentColor
    }

    var body: some View {
        Text(attributedText)
            .modifier(LyricKaraokeFont(font: font))
    }

    /// 只设置前景色属性；不写入字体相关属性，布局与普通 Text 完全一致。
    private var attributedText: AttributedString {
        var attributed = AttributedString(text)
        if filledCount <= 0 {
            attributed.foregroundColor = baseColor
            return attributed
        }
        if filledCount >= offsets.count {
            attributed.foregroundColor = accentColor
            return attributed
        }
        // 中间态：按「最后一个已唱字在显示串里的下标」分界整段上色。
        // 分界而不是逐字集合：已唱前缀里的标点 / 空白跟着亮，视觉上是连续填充；
        // 分界之后（含同一显示字形拆出的多个有效字符）保持底色。
        let accentUntil = offsets[filledCount - 1]
        var index = attributed.startIndex
        var displayIndex = 0
        while index < attributed.endIndex {
            let next = attributed.index(afterCharacter: index)
            attributed[index ..< next].foregroundColor = displayIndex <= accentUntil ? accentColor : baseColor
            index = next
            displayIndex += 1
        }
        return attributed
    }
}

// MARK: - 可选字体

/// `Font?` → 有则应用、无则交给外层环境（`ViewModifier.body` 是 ViewBuilder，分支类型不同无妨）。
private struct LyricKaraokeFont: ViewModifier {
    let font: Font?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let font {
            content.font(font)
        } else {
            content
        }
    }
}
