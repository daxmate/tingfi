//
//  GuideDemoKaraoke.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 跟唱演示；Mac 设置页不含帮助目录）
//
//  跟唱层不再是手绘复刻：歌词行用真机 LyricsLineRow（逐字 / AB 端点小圆点 / 跟唱等大字号），
//  控制条用真机 KaraokeBarContent（三键行 + 四胶囊行），整页按 393×852 画布排版后整体缩放
//  （DemoPhoneCanvas）。演示只喂快照（行号 / 进度 / 倍速 / 循环 / AB），不驱动 KaraokeController。
//  命中几何集中在 DemoKaraokeChrome（真机 pt）：与画布内真组件同一份 KaraokeBarLayout 派生，
//  外壳入口先 DemoPhoneMetrics.canvasPoint 换算一次；画布整体 allowsHitTesting(false)。
//

import SwiftUI

// MARK: - 渲染快照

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
        speedMenuOpen: Bool = false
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
    }

    /// AB 区间（两个端点都在才成立）
    var abLoop: ABLoopState? {
        guard let start = abStart else { return nil }
        return ABLoopState(a: start, b: abEnd)
    }
}

// MARK: - 演示数据

enum DemoKaraokeLyrics {
    /// 每句逐字点亮的时长（秒）
    static let lineDuration: TimeInterval = 3.0

    /// 把 demo 歌词行做成带逐字时间的 LyricsLine（逐字时间按字数均分；显示与高亮与真机同一套）
    static func lines(_ texts: [String]) -> [LyricsLine] {
        texts.enumerated().map { index, text in
            let count = max(LyricAlignmentTextNormalizer.meaningfulOffsets(in: text).count, 1)
            let step = lineDuration / Double(count)
            let timings = (0 ..< count).map { position in
                LyricCharTiming(
                    start: Double(position) * step,
                    end: Double(position + 1) * step
                )
            }
            return LyricsLine(
                timestamp: Double(index) * lineDuration,
                text: text,
                translation: nil,
                roman: nil,
                charTimings: timings
            )
        }
    }
}

// MARK: - 几何（真机 pt）

/// 跟唱层命中几何：全部由 KaraokeBarLayout 与 393×852 画布派生，与画布内真组件同源。
@MainActor
enum DemoKaraokeChrome {
    /// 画布坐标空间名：DemoKaraokeLayer 声明，控制条实测 frame 叠加其原点后换算到画布
    static let canvasSpaceName = "tingfi.demoKaraokeCanvas"
    /// 单行歌词的占位高度（跟唱行高 ≈ 22pt 行高 27 + 上下各 18）
    static let lyricRowHeight: CGFloat = 63
    /// 歌词行数（与 DemoSong 的五句一致）
    static let lyricRowCount = 5
    /// 歌词块中心（占画布高度比例）
    static let lyricCenterFraction: CGFloat = 0.46
    /// 歌词页压暗层透明度（与搬家前的跟唱层一致）
    static let pageScrimOpacity: Double = 0.38
    /// 倍速菜单单行高度
    static let speedOptionHeight: CGFloat = 24
    /// 倍速菜单宽度
    static let speedMenuWidth: CGFloat = 62
    /// 菜单与胶囊的间距
    static let speedMenuGap: CGFloat = 8

    /// 五行歌词的命中带（自上而下）
    static var lyricRows: [CGRect] {
        let total = lyricRowHeight * CGFloat(lyricRowCount)
        let top = DemoPhoneMetrics.canvasHeight * lyricCenterFraction - total / 2
        let width = DemoPhoneMetrics.canvasWidth - DesignTokens.space32 * 2
        return (0 ..< lyricRowCount).map { index in
            CGRect(
                x: (DemoPhoneMetrics.canvasWidth - width) / 2,
                y: top + lyricRowHeight * CGFloat(index),
                width: width,
                height: lyricRowHeight
            )
        }
    }

    static func lyricIndex(at point: CGPoint) -> Int? {
        lyricRows.firstIndex { $0.contains(point) }
    }

    /// 控制条命中几何（真机 pt）
    static func barMetrics(speed: Double, abLoop: ABLoopState?) -> KaraokeBarMetrics {
        KaraokeBarLayout.metrics(
            containerWidth: DemoPhoneMetrics.canvasWidth,
            containerHeight: DemoPhoneMetrics.canvasHeight,
            bottomInset: DemoPhoneMetrics.homeIndicator,
            speed: speed,
            isWaitingABEnd: abLoop.map { $0.b == nil } ?? false
        )
    }

    /// 胶囊最小可点面积（44×44pt，Apple HIG）；只扩命中、不扩绘制
    static let minimumHitSide: CGFloat = 44

    /// 实测命中表（首选）：用控制条上报的真实 frame 扩到 44×44，
    /// 同一行相邻元素扩完若重叠，在实测缝隙中线切开。坐标必须已换算到 393×852 画布 pt。
    /// 任一槽位缺失（首帧 / 布局未完成）返回 nil，调用方回退到 `hitMetrics(barMetrics(...))`。
    static func hitMetrics(from report: KaraokeBarFrameReport) -> KaraokeBarMetrics? {
        guard let bar = report.bar,
              let prev = report.frames[.prev],
              let play = report.frames[.play],
              let next = report.frames[.next],
              let speed = report.frames[.speed],
              let loop = report.frames[.loop],
              let ab = report.frames[.ab],
              let align = report.frames[.align]
        else { return nil }

        let drawn: [KaraokeBarSlot: CGRect] = [
            .prev: prev,
            .play: play,
            .next: next,
            .speed: speed,
            .loop: loop,
            .ab: ab,
            .align: align,
        ]
        var hits = drawn.mapValues(expandedHitRect)
        splitOverlaps(&hits, slots: [.prev, .play, .next], drawn: drawn)
        splitOverlaps(&hits, slots: [.speed, .loop, .ab, .align], drawn: drawn)
        guard let hitPrev = hits[.prev],
              let hitPlay = hits[.play],
              let hitNext = hits[.next],
              let hitSpeed = hits[.speed],
              let hitLoop = hits[.loop],
              let hitAB = hits[.ab],
              let hitAlign = hits[.align]
        else { return nil }
        return KaraokeBarMetrics(
            bar: bar,
            prev: hitPrev,
            play: hitPlay,
            next: hitNext,
            speed: hitSpeed,
            loop: hitLoop,
            ab: hitAB,
            align: hitAlign
        )
    }

    /// 单个命中矩形：中心不变，宽高补到 ≥44pt（只扩命中、不扩绘制）
    private static func expandedHitRect(_ rect: CGRect) -> CGRect {
        let width = max(rect.width, minimumHitSide)
        let height = max(rect.height, minimumHitSide)
        return CGRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        )
    }

    /// 同一行相邻元素扩展后若重叠，按两者实测缝隙中线切开
    private static func splitOverlaps(
        _ hits: inout [KaraokeBarSlot: CGRect],
        slots: [KaraokeBarSlot],
        drawn: [KaraokeBarSlot: CGRect]
    ) {
        for index in 0 ..< (slots.count - 1) {
            let leftSlot = slots[index]
            let rightSlot = slots[index + 1]
            guard let leftDrawn = drawn[leftSlot],
                  let rightDrawn = drawn[rightSlot],
                  var leftHit = hits[leftSlot],
                  var rightHit = hits[rightSlot]
            else { continue }
            let cut = (leftDrawn.maxX + rightDrawn.minX) / 2
            if leftHit.maxX > cut {
                leftHit.size.width = max(0, cut - leftHit.minX)
            }
            if rightHit.minX < cut {
                let right = rightHit.maxX
                rightHit.origin.x = cut
                rightHit.size.width = max(0, right - cut)
            }
            hits[leftSlot] = leftHit
            hits[rightSlot] = rightHit
        }
    }

    /// 胶囊命中表（回退）：在 `barMetrics` 绘制矩形外再向外扩到 44×44。
    /// 相邻胶囊扩完若重叠，在两者原始缝隙中线切开（互不重叠优先）。
    /// 三键行 / 控制条本体的命中沿用原矩形（它们本就有 ≥42pt 边长）。
    static func hitMetrics(_ bar: KaraokeBarMetrics) -> KaraokeBarMetrics {
        let drawn = [bar.speed, bar.loop, bar.ab, bar.align]
        var hits = drawn.map { rect in
            let width = max(rect.width, minimumHitSide)
            let height = max(rect.height, minimumHitSide)
            return CGRect(
                x: rect.midX - width / 2,
                y: rect.midY - height / 2,
                width: width,
                height: height
            )
        }
        for index in 0 ..< (hits.count - 1) {
            let cut = (drawn[index].maxX + drawn[index + 1].minX) / 2
            if hits[index].maxX > cut {
                hits[index].size.width = cut - hits[index].minX
            }
            if hits[index + 1].minX < cut {
                let right = hits[index + 1].maxX
                hits[index + 1].origin.x = cut
                hits[index + 1].size.width = right - cut
            }
        }
        return KaraokeBarMetrics(
            bar: bar.bar,
            prev: bar.prev,
            play: bar.play,
            next: bar.next,
            speed: hits[0],
            loop: hits[1],
            ab: hits[2],
            align: hits[3]
        )
    }

    /// 倍速菜单各行（真机 pt）：菜单贴在倍速胶囊上方
    static func speedOptionRects(speed: Double) -> [CGRect] {
        let options = DemoKaraokeMetrics.speedOptions(excluding: speed)
        guard !options.isEmpty else { return [] }
        let pill = barMetrics(speed: speed, abLoop: nil).speed
        let height = speedOptionHeight * CGFloat(options.count)
        let menu = CGRect(
            x: pill.midX - speedMenuWidth / 2,
            y: pill.minY - speedMenuGap - height,
            width: speedMenuWidth,
            height: height
        )
        return (0 ..< options.count).map { index in
            CGRect(
                x: menu.minX,
                y: menu.minY + speedOptionHeight * CGFloat(index),
                width: menu.width,
                height: speedOptionHeight
            )
        }
    }

    /// 倍速菜单整体矩形（真机 pt）
    static func speedMenuRect(speed: Double) -> CGRect? {
        let rects = speedOptionRects(speed: speed)
        guard let first = rects.first, let last = rects.last else { return nil }
        return first.union(last)
    }
}

// MARK: - 跟唱层

/// 全屏歌词 + 跟唱控制条（一个快照渲染到底，自动分镜与可交互沙盒共用）。
/// 歌词与控制条都是真机组件；演示只决定「哪一行高亮 / 逐字进度 / 控制条升起多少」。
struct DemoKaraokeLayer: View {
    let snapshot: DemoKaraokeSnapshot
    let accentColor: Color
    /// 歌词行（与 DemoSong.lyricLines 同一份）
    let lyrics: [String]
    /// false = 只画控制条（「进入跟唱」分镜复用歌词页本身，保证与起点逐像素一致）
    var showsLyrics = true
    /// 控制条实测 frame（画布 pt）回调：可交互沙盒传入并写进 GuideDemoState
    var onFramesChange: ((KaraokeBarFrameReport) -> Void)?

    @State private var measuredReport: KaraokeBarFrameReport?
    @State private var barOrigin: CGPoint?

    private var displayLines: [LyricsLine] {
        DemoKaraokeLyrics.lines(lyrics)
    }

    private var abRange: ClosedRange<Int>? {
        guard let loop = snapshot.abLoop, let end = loop.b else { return nil }
        return min(loop.a, end) ... max(loop.a, end)
    }

    private var charTime: TimeInterval {
        snapshot.progress * DemoKaraokeLyrics.lineDuration
    }

    var body: some View {
        DemoPhoneCanvas {
            ZStack(alignment: .bottom) {
                // 撑满画布：只画控制条时（进入跟唱分镜）也要贴在底部
                Color.clear
                if showsLyrics {
                    page
                }
                bar
                if showsLyrics, snapshot.speedMenuOpen {
                    speedMenu
                }
            }
            // 控制条实测 frame 以本坐标空间（393×852 画布 pt，缩放前）为基准
            .coordinateSpace(name: DemoKaraokeChrome.canvasSpaceName)
        }
        // 真组件绝不能被真点：点按仍按坐标判定（外壳 DragGesture → GuideDemoState）
        .allowsHitTesting(false)
        .dynamicTypeSize(.large)
        // 真机 LyricsView 默认开封面毛玻璃：演示用「已模糊的封面（宿主铺）+ 深色雾面」同款观感
        .environment(\.colorScheme, .dark)
        .environment(\.appAccentColor, accentColor)
    }

    // MARK: 歌词页

    private var page: some View {
        ZStack {
            // 与真机 LyricsView（封面毛玻璃·深色）同款：模糊封面已由宿主铺底，这里只加雾面与压暗
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(DemoKaraokeChrome.pageScrimOpacity)
            lyricsLayer
        }
    }

    private var lyricsLayer: some View {
        ZStack {
            LyricsLinesDisplay(
                lines: displayLines,
                activeIndex: snapshot.line,
                karaokeOn: true,
                time: charTime,
                abLoop: snapshot.abLoop,
                emphasisRange: abRange
            )
            .opacity(1 - snapshot.plain)

            // 退出跟唱：同一份行渲染切回普通歌词色（不另写第二套字体）
            LyricsLinesDisplay(
                lines: displayLines,
                activeIndex: snapshot.line,
                karaokeOn: false,
                time: charTime,
                abLoop: nil
            )
            .opacity(snapshot.plain)
        }
        .frame(
            width: DemoPhoneMetrics.canvasWidth,
            height: DemoKaraokeChrome.lyricRowHeight * CGFloat(DemoKaraokeChrome.lyricRowCount)
        )
        .position(
            x: DemoPhoneMetrics.canvasWidth / 2,
            y: DemoPhoneMetrics.canvasHeight * DemoKaraokeChrome.lyricCenterFraction
        )
    }

    // MARK: 控制条

    private var metrics: KaraokeBarMetrics {
        DemoKaraokeChrome.barMetrics(speed: snapshot.speed, abLoop: snapshot.abLoop)
    }

    private var bar: some View {
        KaraokeBarContent(
            playing: snapshot.playing,
            speed: snapshot.speed,
            isSingleLineLoop: snapshot.loop,
            abLoop: snapshot.abLoop,
            entryNotice: nil,
            noticeText: snapshot.notice,
            hasAlignedLyrics: false,
            canAlign: false,
            onFramesChange: { report in handleFrameReport(report) }
        )
        .padding(.bottom, DemoPhoneMetrics.homeIndicator + KaraokeBarLayout.barBottomPadding)
        .opacity(min(1, snapshot.visible * 1.25))
        .offset(y: CGFloat(1 - snapshot.visible) * (metrics.bar.height + DesignTokens.space16))
        .background { barOriginReader }
        .onPreferenceChange(DemoKaraokeBarOriginKey.self) { origin in
            guard onFramesChange != nil else { return }
            barOrigin = origin
            publishFrameReport()
        }
    }

    // MARK: - 实测几何（控制条本地 → 画布 pt）

    private var barOriginReader: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: DemoKaraokeBarOriginKey.self,
                value: proxy.frame(in: .named(DemoKaraokeChrome.canvasSpaceName)).origin
            )
        }
    }

    private func handleFrameReport(_ report: KaraokeBarFrameReport) {
        guard onFramesChange != nil else { return }
        measuredReport = report
        publishFrameReport()
    }

    /// 控制条 frame 是相对自身原点的；加上实测原点到画布坐标后交给状态机命中
    private func publishFrameReport() {
        guard let onFramesChange, let report = measuredReport, let origin = barOrigin else { return }
        var frames: [KaraokeBarSlot: CGRect] = [:]
        for (slot, rect) in report.frames {
            frames[slot] = rect.offsetBy(dx: origin.x, dy: origin.y)
        }
        onFramesChange(
            KaraokeBarFrameReport(
                frames: frames,
                bar: report.bar.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
            )
        )
    }

    // MARK: 倍速菜单（演示自绘；真机是系统 Menu）

    @ViewBuilder private var speedMenu: some View {
        let options = DemoKaraokeMetrics.speedOptions(excluding: snapshot.speed)
        let rects = DemoKaraokeChrome.speedOptionRects(speed: snapshot.speed)
        ZStack {
            if let menu = DemoKaraokeChrome.speedMenuRect(speed: snapshot.speed) {
                RoundedRectangle(cornerRadius: DesignTokens.radius10)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: DesignTokens.radius10)
                            .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                    }
                    .frame(width: menu.width, height: menu.height)
                    .position(x: menu.midX, y: menu.midY)
            }
            ForEach(Array(options.enumerated()), id: \.offset) { item in
                if rects.indices.contains(item.offset) {
                    Text(String(format: "%.1fx", item.element))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.9))
                        .frame(width: rects[item.offset].width, height: rects[item.offset].height)
                        .position(x: rects[item.offset].midX, y: rects[item.offset].midY)
                }
            }
        }
    }
}

// MARK: - 实测几何上报

/// 控制条在画布坐标空间里的原点（frame 换算用；只在可交互沙盒里上报）
private struct DemoKaraokeBarOriginKey: PreferenceKey {
    static var defaultValue: CGPoint? { nil }

    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) {
        if let next = nextValue() { value = next }
    }
}

// MARK: - 倍速档位

enum DemoKaraokeMetrics {
    /// 倍速档位：读真实 KaraokeController.speedLevels；读不到时镜像常用四档。
    /// KaraokeController 是 @MainActor，读它的静态档位也必须留在主线程。
    @MainActor
    static func speedOptions(excluding current: Double) -> [Double] {
        let levels = KaraokeController.speedLevels.isEmpty
            ? [0.75, 1.0, 1.25, 1.5]
            : KaraokeController.speedLevels
        return levels.filter { $0 != current }
    }
}
