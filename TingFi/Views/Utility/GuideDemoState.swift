//
//  GuideDemoState.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 可交互演示沙盒的状态机）
//
//  一条演示 = 一台 200×434 的手机沙盒 + 一个状态机。自动演示只播一次（3.2s），
//  播完停在「该手势的结果」；用户一碰就交权（hasInteracted 永久 true，不再自动播）。
//  手势只做「方向 + 起点区域」的粗分类，具体视觉由 GuideDemoView / Player / Scenes 渲染。
//

import SwiftUI

/// 沙盒当前页面（与真实播放页的三个覆盖层一一对应）
enum DemoMode {
    case player
    case lyrics
    case search
    case karaoke
}

/// 200×434 沙盒的几何与缩放常量（比例来自拍板的 HTML 原型 300×652）
enum DemoPhoneMetrics {
    static let width: CGFloat = 200
    static let height: CGFloat = 434
    static let corner: CGFloat = DesignTokens.radius24
    static let cardCorner: CGFloat = DesignTokens.radius20
    static let cardInset: CGFloat = 5
    static let cardTop: CGFloat = 20
    static let coverSize: CGFloat = 124
    static let coverTop: CGFloat = 38
    static let swipeThreshold: CGFloat = 36
    /// 10.5pt（时间 / 角标）：落在 font12 与 font9 之间，按比例取
    static let smallFont: CGFloat = DesignTokens.font12 * 0.875
    /// 10pt（「试一下」提示）
    static let hintFont: CGFloat = DesignTokens.font12 * 0.833

    /// 封面区域：左右滑切歌的起点判定
    static var coverRect: CGRect {
        CGRect(x: (width - coverSize) / 2, y: coverTop, width: coverSize, height: coverSize)
    }

    /// 小歌词窗：单击进全屏歌词的命中区
    static var miniLyricsRect: CGRect {
        CGRect(x: width * 0.08, y: coverTop + coverSize + 50, width: width * 0.84, height: 64)
    }

    /// 抓手条：下拉收起播放页的起点（不抢页面滚动）
    static var grabberRect: CGRect {
        CGRect(x: 0, y: 0, width: width, height: coverTop + 18)
    }

    /// 底部控制区：上滑展开更多控制的起点
    static var controlZone: CGRect {
        CGRect(x: 0, y: height * 0.74, width: width, height: height * 0.26)
    }
}

/// 演示沙盒状态（@Observable，视图直接读属性；动画在状态里发起）
@MainActor
@Observable
final class GuideDemoState {
    let kind: GuideDemoKind

    // MARK: 状态（任务包钉死的字段）

    var songIndex: Int
    var mode: DemoMode = .player
    var panelOpen = false
    var karaokeOn = false
    var hasInteracted = false
    var introPhase: Double = 0
    var showHint = false

    // MARK: 过渡量（自动演示与真实交互共用同一套渲染参数）

    /// 0…1 封面滑出进度（0 = 当前曲目，1 = 下一首已落位）
    var coverSlide: Double = 0
    var incomingIndex: Int?
    /// 0…1 下拉收起播放页
    var dismiss: Double = 0
    /// 0…1 跟唱逐字进度
    var karaokeProgress: Double = 0
    var searchTyped = 0
    var searchAppear: Double = 0

    @ObservationIgnored private(set) var introStart = Date()
    @ObservationIgnored private var lastTapAt: Date?
    @ObservationIgnored private var swipeTask: Task<Void, Never>?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var introTask: Task<Void, Never>?
    @ObservationIgnored private var introStarted = false
    @ObservationIgnored private var prefersReducedMotion = false

    /// 交互动画：Reduce Motion 时为 nil（视图层同步用 .none）
    private var snappy: Animation? { prefersReducedMotion ? nil : .snappy }

    init(kind: GuideDemoKind) {
        self.kind = kind
        let base = DemoSong.forKind(kind)
        songIndex = DemoSong.all.firstIndex { $0.id == base.id } ?? 0
    }

    var song: DemoSong { DemoSong.all[songIndex] }
    var incomingSong: DemoSong? { incomingIndex.map { DemoSong.all[$0] } }

    // MARK: - 自动演示（一次性）

    func beginIntro(reduceMotion: Bool) {
        guard !introStarted, kind != .none else { return }
        introStarted = true
        prefersReducedMotion = reduceMotion
        introStart = Date()
        if prefersReducedMotion {
            introPhase = 1
            settleIntro()
            showHint = true
            return
        }
        introTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard let self, !Task.isCancelled, !hasInteracted else { return }
            introPhase = 1
            settleIntro()
            withAnimation(.easeOut(duration: 0.2)) { showHint = true }
        }
    }

    /// 引导结束时的「结果状态」——与最后一帧画面保持一致
    private func settleIntro() {
        switch kind {
        case .artworkSwipe:
            songIndex = (songIndex + 1) % DemoSong.all.count
        case .pullClose:
            break
        case .expandControls:
            panelOpen = true
        case .openFullLyrics:
            mode = .lyrics
        case .searchLyrics:
            mode = .search
            searchTyped = 3
            searchAppear = 1
        case .karaokeEnter, .karaokeControls:
            mode = .karaoke
            karaokeOn = true
            karaokeProgress = 1
        case .karaokeExit:
            mode = .lyrics
            karaokeOn = false
        case .none:
            break
        }
    }

    /// 任何触摸：停自动演示、收起提示。中途打断时，若已过半则直接落到结果状态，避免画面跳回
    func touch() {
        guard !hasInteracted else { return }
        hasInteracted = true
        introTask?.cancel()
        introTask = nil
        if showHint {
            withAnimation(.easeOut(duration: 0.2)) { showHint = false }
        } else {
            showHint = false
        }
        if introPhase < 1 {
            let interruptedAt = introPhase
            introPhase = 1
            if interruptedAt > 0.6 { settleIntro() }
        }
    }

    // MARK: - 点按

    func tap(at point: CGPoint, reduceMotion: Bool) {
        if mode == .player {
            if DemoPhoneMetrics.miniLyricsRect.contains(point) {
                openLyrics()
            }
            return
        }
        guard mode == .lyrics || mode == .karaoke else { return }
        // 歌词页单击没有独立动作 ⇒ 双击可以立即判定，不需要给单击加延迟
        if let last = lastTapAt, Date.now.timeIntervalSince(last) < 0.35 {
            lastTapAt = nil
            toggleKaraoke(reduceMotion: reduceMotion)
        } else {
            lastTapAt = Date.now
        }
    }

    // MARK: - 水平手势

    func swipe(horizontal direction: Int, from point: CGPoint, reduceMotion: Bool) {
        switch mode {
        case .player:
            if DemoPhoneMetrics.coverRect.contains(point) {
                switchSong(by: direction, reduceMotion: reduceMotion)
            } else if direction < 0 {
                openLyrics()
            } else {
                openSearch(reduceMotion: reduceMotion)
            }
        case .lyrics:
            if direction > 0 { backToPlayer() }
        case .karaoke:
            if direction < 0 { exitKaraoke() } else { backToPlayer() }
        case .search:
            backToPlayer()
        }
    }

    /// 封面左/右滑：当前曲目先滑出、下一首从反侧滑入，文字与毛玻璃底色同时换
    private func switchSong(by direction: Int, reduceMotion: Bool) {
        guard swipeTask == nil else { return }
        let count = DemoSong.all.count
        let target = (songIndex + direction + count) % count
        guard target != songIndex else { return }
        if prefersReducedMotion {
            songIndex = target
            return
        }
        incomingIndex = target
        withAnimation(.timingCurve(0.22, 0.9, 0.28, 1, duration: 0.26)) {
            coverSlide = 1
        }
        swipeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(270))
            guard let self, !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                songIndex = target
                coverSlide = 0
                incomingIndex = nil
            }
            swipeTask = nil
        }
    }

    // MARK: - 垂直手势

    func swipeUp(from point: CGPoint) {
        guard mode == .player, !panelOpen, DemoPhoneMetrics.controlZone.contains(point) else { return }
        withAnimation(snappy) { panelOpen = true }
    }

    /// 下滑：覆盖层/面板 → 收起；播放页只有从抓手条起手才演示「下拉收起」，
    /// 其余垂直位移一律留给帮助页 ScrollView（不抢滚动）
    func swipeDown(from point: CGPoint, reduceMotion: Bool) {
        if mode != .player {
            backToPlayer()
            return
        }
        if panelOpen {
            withAnimation(snappy) { panelOpen = false }
            return
        }
        guard DemoPhoneMetrics.grabberRect.contains(point) else { return }
        dismissBounce(reduceMotion: reduceMotion)
    }

    private func dismissBounce(reduceMotion: Bool) {
        guard dismissTask == nil else { return }
        guard !prefersReducedMotion else { return }
        withAnimation(.easeIn(duration: 0.28)) { dismiss = 1 }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(620))
            guard let self, !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss = 0 }
            dismissTask = nil
        }
    }

    // MARK: - 页面切换

    private func openLyrics() {
        karaokeOn = false
        karaokeProgress = 0
        withAnimation(snappy) { mode = .lyrics }
    }

    private func openSearch(reduceMotion: Bool) {
        mode = .search
        searchTyped = 0
        searchAppear = 0
        searchTask?.cancel()
        guard !prefersReducedMotion else {
            searchTyped = 3
            searchAppear = 1
            return
        }
        searchTask = Task { [weak self] in
            guard let self else { return }
            for step in 1 ... 3 {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.1)) { searchTyped = step }
            }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) { searchAppear = 1 }
        }
    }

    private func toggleKaraoke(reduceMotion: Bool) {
        karaokeOn.toggle()
        if karaokeOn {
            karaokeProgress = prefersReducedMotion ? 0.55 : 0
            withAnimation(snappy) { mode = .karaoke }
            if !prefersReducedMotion {
                withAnimation(.linear(duration: 2.2)) { karaokeProgress = 1 }
            }
        } else {
            karaokeProgress = 0
            withAnimation(snappy) { mode = .lyrics }
        }
    }

    private func exitKaraoke() {
        karaokeOn = false
        karaokeProgress = 0
        withAnimation(snappy) { mode = .lyrics }
    }

    private func backToPlayer() {
        karaokeOn = false
        karaokeProgress = 0
        searchTyped = 0
        searchAppear = 0
        withAnimation(snappy) {
            mode = .player
            panelOpen = false
        }
    }
}

// MARK: - 相位工具

/// 相位区间 → 0...1 线性进度（区间外夹紧）
func ramp(_ phase: Double, _ from: Double, _ to: Double) -> Double {
    guard to > from else { return 0 }
    return min(1, max(0, (phase - from) / (to - from)))
}

/// smoothstep：让分镜起落不那么机械
func ease(_ t: Double) -> Double {
    t * t * (3 - 2 * t)
}

/// 五阶缓出：起步快、收尾慢（封面滑出 / 全屏歌词推开用）
func outQuint(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    return 1 - pow(1 - x, 5)
}

/// back 缓出：末段轻微过冲（跟唱控制条升起用）
func backOut(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    let c = 1.70158
    let y = x - 1
    return 1 + (c + 1) * y * y * y + c * y * y
}
