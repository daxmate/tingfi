//
//  GuideDemoState.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 可交互演示沙盒的状态机）
//
//  一条演示 = 一台 200×434 的手机沙盒 + 一个状态机。进场自动演一遍
//  （DemoPhoneMetrics.introDuration = 4.4s，一次性），时间轴统一四段：
//    0.00–0.06 静止起点（给眼睛落点）
//    0.06–0.52 做动作（手势指示可见）
//    0.52–0.76 停住展示结果（指示消失）
//    0.78–1.00 退回起点（反向收）
//  phase == 1 的画面与 resetToStart() 的状态逐项一致——下一帧就切到可交互沙盒，
//  所以「演完」不是停在结果态，而是交回用户能自己操作的起点。
//  用户一碰即永久交权（hasInteracted = true，不再自动播）；任何时刻触摸都直接落回起点。
//  跟唱子状态与播放顺序四态都在这里；几何在 GuideDemoMetrics，绘制在 Player / Karaoke / Scenes。
//

import SwiftUI

/// 演示沙盒状态（@Observable，视图直接读属性；动画在状态里发起）
@MainActor
@Observable
final class GuideDemoState {
    let kind: GuideDemoKind

    // MARK: 自动引导

    var introPhase: Double = 0
    var showHint = false
    var hasInteracted = false

    // MARK: 页面与面板

    var songIndex: Int
    var mode: DemoMode = .player
    var panelOpen = false
    var karaokeOn = false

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

    // MARK: 播放顺序四态

    /// 播放页面板里的顺序键（复用真实枚举，图标走 PlaybackOrderMode.systemImageName）
    var orderMode: PlaybackOrderMode = .sequential
    /// 面板里正在做按下反馈的键（0 顺序 / 1 队列 / 2 隔空播放 / 3 删除）
    var panelPressed: Int?

    // MARK: 跟唱子状态

    var karaokeLine = 0
    var karaokePlaying = true
    var karaokeSpeed: Double = 1.0
    var singleLineLoop = false
    /// AB 起点（nil = 未启用 AB）
    var abStart: Int?
    /// AB 终点（nil = 正在等用户点歌词设终点）
    var abEnd: Int?
    /// 跟唱条上方的短提示（对齐入口 / AB 等终点）
    var karaokeNotice: String?
    var speedMenuOpen = false
    /// 跟唱控制条的实测几何（画布 pt；由 DemoKaraokeLayer 上报）
    /// 命中优先用这份真实 frame，首帧缺失才回退到布局估算
    var karaokeFrames: KaraokeBarFrameReport?

    // MARK: 内部

    @ObservationIgnored private(set) var introStart = Date()
    @ObservationIgnored private var lastTapAt: Date?
    @ObservationIgnored private var swipeTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var introTask: Task<Void, Never>?
    @ObservationIgnored private var karaokeTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var pressTask: Task<Void, Never>?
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

    /// 跟唱层的当前快照（视图只读；交互改的是上面那些状态）
    var karaokeSnapshot: DemoKaraokeSnapshot {
        DemoKaraokeSnapshot(
            line: karaokeLine,
            playing: karaokePlaying,
            speed: karaokeSpeed,
            loop: singleLineLoop,
            abStart: abStart,
            abEnd: abEnd,
            progress: karaokeProgress,
            visible: 1,
            notice: karaokeNotice,
            speedMenuOpen: speedMenuOpen
        )
    }

    // MARK: - 自动演示（一次性）

    func beginIntro(reduceMotion: Bool) {
        guard !introStarted, kind != .none, !kind.isFlowScreen else { return }
        introStarted = true
        prefersReducedMotion = reduceMotion
        introStart = Date()
        showHint = false
        if prefersReducedMotion {
            // Reduce Motion：没有可看的位移/缩放，整段动作动画直接跳过，
            // 一步落到起点并给提示（不播「演一遍」）。
            introPhase = 1
            resetToStart()
            showHint = true
            return
        }
        introTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DemoPhoneMetrics.introDuration))
            guard let self, !Task.isCancelled, !hasInteracted else { return }
            introPhase = 1
            resetToStart()
            withAnimation(.easeOut(duration: 0.2)) { showHint = true }
        }
    }

    /// 任何触摸：取消所有进行中的动画 → 立即落回起点 → 隐藏提示 → 永久交权。
    /// 不允许停在半路（旧实现「已过半就落结果态」会让用户拿不到可操作起点）。
    func touch() {
        guard !hasInteracted else { return }
        hasInteracted = true
        introTask?.cancel()
        introTask = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            introPhase = 1
            showHint = false
            resetToStart()
        }
    }

    /// 逐 kind 的「起点状态」：用户从这里能自己做出该手势，且与分镜 phase == 1 一致。
    private func resetToStart() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cancelMotionTasks()
            coverSlide = 0
            incomingIndex = nil
            dismiss = 0
            searchTyped = 0
            searchAppear = 0
            panelPressed = nil
            speedMenuOpen = false
            karaokeNotice = nil
            resetKaraokeState()
            orderMode = .sequential

            switch kind {
            case .artworkSwipe, .pullClose, .expandControls, .orderModes, .openFullLyrics, .searchLyrics:
                mode = .player
                panelOpen = kind == .orderModes
            case .karaokeEnter:
                mode = .lyrics
                panelOpen = false
                karaokeOn = false
            case .karaokeControls:
                mode = .karaoke
                panelOpen = false
                karaokeOn = true
            case .smartLibrary, .syncPairing, .syncResult, .eqSettings, .appearance, .importFiles:
                // 第二类屏幕族有自己的步骤机（GuideDemoFlow），这里只保证状态归零
                return
            case .none:
                return
            }
            songIndex = DemoSong.all.firstIndex { $0.id == DemoSong.forKind(kind).id } ?? 0
        }
    }

    private func resetKaraokeState() {
        karaokeLine = 0
        karaokePlaying = true
        karaokeSpeed = 1.0
        singleLineLoop = false
        abStart = nil
        abEnd = nil
        karaokeProgress = 0
        karaokeFrames = nil
    }

    private func cancelMotionTasks() {
        swipeTask?.cancel()
        swipeTask = nil
        searchTask?.cancel()
        searchTask = nil
        karaokeTask?.cancel()
        karaokeTask = nil
        noticeTask?.cancel()
        noticeTask = nil
        pressTask?.cancel()
        pressTask = nil
    }

    // MARK: - 点按

    func tap(at point: CGPoint, reduceMotion: Bool) {
        switch mode {
        case .player:
            tapPlayer(at: point)
        case .lyrics:
            // 歌词页单击没有独立动作 ⇒ 双击可以立即判定，不需要给单击加延迟
            if isDoubleTap() { toggleKaraoke() }
        case .karaoke:
            // 跟唱层命中表全是真机 pt：入口换算在 tapKaraoke 里做一次
            tapKaraoke(at: point)
        case .search:
            break
        }
    }

    private func tapPlayer(at point: CGPoint) {
        // 画布 200×434 → 真机 pt（393×852）只在入口换算一次；下面的命中表全是真机 pt
        let canvasPoint = DemoPhoneMetrics.canvasPoint(point)
        // 播放页已收起：只有点迷你条才回播放页，其余位置不响应（真实 App 里底下是媒体库首页）
        if dismiss > 0 {
            // 迷你条命中区仍由 DemoMiniPlayerMetrics 定义（沙盒坐标），换算到真机 pt 再比对
            if DemoPhoneMetrics.canvasRect(DemoMiniPlayerMetrics.barRect).contains(canvasPoint) { reopenPlayer() }
            return
        }
        if panelOpen {
            let cells = DemoPlayerChrome.toolRowCells(panelOpen: true)
            if let index = cells.firstIndex(where: { $0.contains(canvasPoint) }) {
                pressPanelItem(index)
                return
            }
        }
        if DemoPlayerChrome.miniLyricsBand(panelOpen: panelOpen).contains(canvasPoint) {
            openLyrics()
        }
    }

    private func isDoubleTap() -> Bool {
        if let last = lastTapAt, Date.now.timeIntervalSince(last) < 0.35 {
            lastTapAt = nil
            return true
        }
        lastTapAt = Date.now
        return false
    }

    // MARK: - 播放页面板

    /// 顺序键循环四态；其余三键只做按下视觉（真实 App 里打开 sheet / 系统路由，演示不模拟）
    func pressPanelItem(_ index: Int) {
        if index == 0 { advanceOrderMode() }
        pressTask?.cancel()
        panelPressed = index
        pressTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            panelPressed = nil
        }
    }

    private func advanceOrderMode() {
        let count = PlaybackOrderMode.allCases.count
        let next = (orderMode.rawValue + 1) % count
        orderMode = PlaybackOrderMode(rawValue: next) ?? .sequential
    }

    // MARK: - 跟唱交互

    private func tapKaraoke(at point: CGPoint) {
        // 画布 200×434 → 真机 pt（393×852）只在入口换算一次；下面的命中表全是真机 pt
        let canvasPoint = DemoPhoneMetrics.canvasPoint(point)
        // 双击判定必须在任何按钮 / 歌词命中之前：真实跟唱页双击任意位置退出，
        // 歌词行命中带覆盖大半个屏幕，放在最后会被两次歌词点按吃掉。
        if isDoubleTap() {
            exitKaraoke()
            return
        }
        let abLoop = abStart.map { ABLoopState(a: $0, b: abEnd) }
        // 首选控制条实测 frame（44×44 扩展 + 缝隙中线切开）；首帧未上报时回退到布局估算
        let measured = karaokeFrames.flatMap { DemoKaraokeChrome.hitMetrics(from: $0) }
        let fallback = DemoKaraokeChrome.hitMetrics(
            DemoKaraokeChrome.barMetrics(speed: karaokeSpeed, abLoop: abLoop)
        )
        let hits = measured ?? fallback

        if speedMenuOpen {
            let options = DemoKaraokeChrome.speedOptionRects(speed: karaokeSpeed)
            if let index = options.firstIndex(where: { $0.contains(canvasPoint) }) {
                selectSpeed(at: index)
            }
            withAnimation(.easeOut(duration: 0.12)) { speedMenuOpen = false }
            return
        }

        if hits.play.contains(canvasPoint) {
            toggleKaraokePlayback()
            return
        }
        if hits.prev.contains(canvasPoint) {
            stepKaraokeLine(-1)
            return
        }
        if hits.next.contains(canvasPoint) {
            stepKaraokeLine(1)
            return
        }
        if hits.speed.contains(canvasPoint) {
            guard !DemoKaraokeMetrics.speedOptions(excluding: karaokeSpeed).isEmpty else { return }
            withAnimation(.easeOut(duration: 0.12)) { speedMenuOpen = true }
            return
        }
        if hits.loop.contains(canvasPoint) {
            singleLineLoop.toggle()
            return
        }
        if hits.ab.contains(canvasPoint) {
            toggleABLoop()
            return
        }
        if hits.align.contains(canvasPoint) {
            // 真实 App 里这里跑时间轴对齐；演示只给「准备中」提示，不跑真实对齐
            showNotice("lyrics.align.entry.preparing".localized)
            return
        }
        if let index = DemoKaraokeChrome.lyricIndex(at: canvasPoint) {
            selectKaraokeLine(index)
            return
        }
    }

    private func toggleKaraokePlayback() {
        karaokePlaying.toggle()
        if karaokePlaying {
            startKaraokeTicker()
        } else {
            karaokeTask?.cancel()
            karaokeTask = nil
        }
    }

    /// 上一句 / 下一句：夹紧到歌词行范围，逐字进度归零重新开始
    private func stepKaraokeLine(_ delta: Int) {
        let lines = song.lyricLines
        guard !lines.isEmpty else { return }
        karaokeLine = min(lines.count - 1, max(0, karaokeLine + delta))
        karaokeProgress = 0
        if karaokePlaying { startKaraokeTicker() }
    }

    /// 点歌词行：AB 等终点时优先设 B；否则按 clickLine 语义跳句并高亮
    private func selectKaraokeLine(_ index: Int) {
        if let start = abStart, abEnd == nil {
            // B 在 A 前面时交换端点，保证区间永远正向
            abStart = min(start, index)
            abEnd = max(start, index)
            karaokeNotice = nil
            return
        }
        karaokeLine = index
        karaokeProgress = 0
        if karaokePlaying { startKaraokeTicker() }
    }

    /// AB：未启用 → 以当前行为 A 等终点；已启用 → 单击退出（真实 KaraokeController 语义）
    private func toggleABLoop() {
        if abStart != nil {
            abStart = nil
            abEnd = nil
            karaokeNotice = nil
        } else {
            abStart = karaokeLine
            // 等选终点提示由 KaraokeBarContent 按 abLoop.b == nil 自己出（单一口径）
            abEnd = nil
            karaokeNotice = nil
        }
    }

    private func selectSpeed(at index: Int) {
        let options = DemoKaraokeMetrics.speedOptions(excluding: karaokeSpeed)
        guard options.indices.contains(index) else { return }
        karaokeSpeed = options[index]
    }

    private func showNotice(_ text: String) {
        noticeTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { karaokeNotice = text }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { karaokeNotice = nil }
        }
    }

    /// 逐字进度：60ms 一跳，约 3s 点亮一行；暂停即冻结，AB 到 B 回 A，单句循环到句尾重来
    private func startKaraokeTicker() {
        karaokeTask?.cancel()
        guard mode == .karaoke, karaokePlaying else { return }
        karaokeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !Task.isCancelled else { return }
                guard mode == .karaoke, karaokePlaying else { return }
                if let start = abStart, let end = abEnd, end > start, karaokeLine >= end {
                    karaokeLine = start
                    karaokeProgress = 0
                    continue
                }
                if karaokeProgress < 1 {
                    karaokeProgress = min(1, karaokeProgress + 0.02)
                } else if singleLineLoop || abStart != nil {
                    karaokeProgress = 0
                }
            }
        }
    }

    // MARK: - 水平手势

    func swipe(horizontal direction: Int, from point: CGPoint, reduceMotion: Bool) {
        switch mode {
        case .player:
            // 播放页已收起：底下是媒体库首页，左右滑不再切歌 / 开歌词搜索
            guard dismiss == 0 else { return }
            // 画布坐标 → 真机 pt（命中表全是真机 pt）
            if DemoPlayerChrome.coverRect.contains(DemoPhoneMetrics.canvasPoint(point)) {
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
        // 画布坐标 → 真机 pt（命中表全是真机 pt）
        guard mode == .player, dismiss == 0, !panelOpen,
              DemoPlayerChrome.controlZone.contains(DemoPhoneMetrics.canvasPoint(point)) else { return }
        withAnimation(snappy) { panelOpen = true }
    }

    /// 下滑：覆盖层 / 面板 → 收起；播放页其余位置一律视为「下拉收起播放页」。
    /// 卡片内拖拽已全部归演示（GuideDemoView 用 .gesture），所以这里不再判抓手区。
    func swipeDown(from point: CGPoint, reduceMotion: Bool) {
        if mode != .player {
            backToPlayer()
            return
        }
        if panelOpen {
            withAnimation(snappy) { panelOpen = false }
            return
        }
        dismissPlayer()
    }

    /// 下拉收起：卡片下滑到 media 库首页（dismiss = 1）后**停在那里**，不再自动弹回。
    /// Reduce Motion 没有可看的位移，直接落到收起态。
    private func dismissPlayer() {
        guard dismiss < 1 else { return }
        if prefersReducedMotion {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss = 1 }
            return
        }
        withAnimation(.easeIn(duration: 0.28)) { dismiss = 1 }
    }

    /// 点迷你条：播放页弹回（与下拉同一 spring 曲线族；Reduce Motion 瞬时归位）。
    func reopenPlayer() {
        guard mode == .player, dismiss > 0 else { return }
        withAnimation(snappy) { dismiss = 0 }
    }

    // MARK: - 页面切换

    private func openLyrics() {
        karaokeOn = false
        karaokeProgress = 0
        karaokeTask?.cancel()
        karaokeTask = nil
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

    /// 全屏歌词页双击：进入 / 退出跟唱
    private func toggleKaraoke() {
        karaokeOn.toggle()
        if karaokeOn {
            karaokeProgress = 0
            withAnimation(snappy) { mode = .karaoke }
            startKaraokeTicker()
        } else {
            exitKaraoke()
        }
    }

    private func exitKaraoke() {
        karaokeOn = false
        karaokeProgress = 0
        karaokeTask?.cancel()
        karaokeTask = nil
        withAnimation(snappy) { mode = .lyrics }
    }

    private func backToPlayer() {
        karaokeOn = false
        karaokeProgress = 0
        karaokeTask?.cancel()
        karaokeTask = nil
        searchTyped = 0
        searchAppear = 0
        withAnimation(snappy) {
            mode = .player
            panelOpen = false
        }
    }
}
