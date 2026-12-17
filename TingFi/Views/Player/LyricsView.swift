//
//  LyricsView.swift
//  TingFi
//
//  全屏歌词页**视图壳**：stored property（注入 / 状态）+ `body` 装配 + `#Preview`。
//  其余按职责分片（2026-09-21 拆分，纯搬家、无逻辑变更）：
//    · Views/Player/LyricsView+LyricsContent.swift — 同步 / 纯文本歌词渲染 + 活动行自动滚动
//    · Views/Player/LyricsView+EmptyStates.swift   — 加载中 / 纯音乐 / 无歌词 占位视图

import SwiftUI

struct LyricsView: View {
    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    /// 分片：跨文件可见（原 private）
    @Environment(\.appAccentColor) var accentColor
    let lyrics: Lyrics?
    let currentTime: TimeInterval
    let isLoading: Bool
    /// 当前曲目键（stableId；nil = 无曲目 → 不应用逐行偏移）。
    let trackKey: String?
    /// 播放器当前是否在播（调整态进入时据此记住「原本在播 → 完成后续播」）。
    var isPlaying: Bool = false
    let onClose: () -> Void
    /// 自制歌词入口（nil = 不显示）：closure 注入，叶子视图不新增服务依赖。
    var onCreateLyrics: (() -> Void)?

    // MARK: 调整态（T3.1）播放控制闭包
    //
    // 本页不连 PlayerEngine（Preview / 帮助页演示不带引擎也能编译）；播放控制由
    // LiveLyricsSheet 注入。⚠️ 参数一律是**歌词轴**时间，`+deviceOffset` 的换算在注入侧做。

    /// 进入调整态时暂停播放。
    var onAdjustPause: (() -> Void)?
    /// 退出调整态时续播（进入前在播才调用）。
    var onAdjustResume: (() -> Void)?
    /// 循环试听 / 回跳：seek 到某歌词轴时间。
    var onAdjustSeek: ((TimeInterval) -> Void)?
    /// 试听开始：播放。
    var onAdjustPlay: (() -> Void)?
    /// 试听停止：暂停（保持暂停，不续播）。
    var onAdjustPausePlayback: (() -> Void)?
    @State private var scrollTarget: Int?
    /// 分片：跨文件可见（原 private）
    @State var settings = DeleteSettings.load()
    @State private var dragX: CGFloat = 0
    /// 首次进入全屏歌词页的手势提示气泡
    @State private var showHint = false
    /// 上次自动滚动的行号：仅 activeIndex 变化才 scrollTo（替代每 tick 全量遍历 + 对未变行也发起滚动）
    /// 分片：跨文件可见（原 private）
    @State var lastScrolledIndex: Int?
    /// 高亮行居中探针（引用类型：几何回调写、滚动回调读）：落定后重锚的偏差判定 + 诊断日志。
    /// 分片：跨文件可见（原 private）
    @State var centerProbe = LyricsCenterMetrics.Probe()
    /// 高亮行实测高度推出的占位（pt）；nil = 首次测量前（回落档位公式）。
    /// 只在落定重锚 / 尺寸变化时刷新，且 |Δ| > 0.5pt 才写入。
    /// 分片：跨文件可见（原 private）
    @State var measuredInset: CGFloat?
    /// 「手动滚动 → 暂停自动跟随」状态（用户拍板 2026-10-12）：
    /// true = 自动滚动跟随当前行；普通模式用户手动滚动后置 false（画面不再被自动拉回），
    /// 点「回到当前行」/ 点任意歌词行 / 切歌（歌词变化）/ 切换跟唱模式 → 恢复 true。
    /// 跟唱模式的自动滚动语义不受本状态影响（见 updateActiveLineAndScroll）。
    /// 分片：跨文件可见（原 private）
    @State var isFollowing = true
    /// 「用户正在手动滚动」状态（用户拍板 2026-10-12）：普通模式用户开始滚动置 true、
    /// 滚动停止（.idle）置 false；配合 isFollowing 决定是否满足「停止滚动后到下一句才回中」
    /// （判据唯一事实源 LyricsFollowPolicy）。跟唱模式不介入本状态。
    /// 分片：跨文件可见（原 private）
    @State var isScrollActive = false
    /// 分片：跨文件可见（原 private）
    @Environment(KaraokeController.self) var karaoke
    /// 歌词延迟补偿（按输出路由存；组合根注入，视图层不碰 .shared）。
    @Environment(LyricOffsetStore.self) private var lyricOffsetStore
    /// 歌词逐行偏移（默认值在非视图文件；见 LyricLineOffsetStore）。
    @Environment(\.lyricLineOffsetStore) var lineOffsetStore
    /// 行偏移变更计数：只用来强制 body 重算（暂停时 currentTime 不动）。
    @State var lineOffsetRevision = 0
    /// 整首偏移（按歌曲存；默认值在非视图文件；见 LyricSongOffsetStore）。
    @Environment(\.lyricSongOffsetStore) var songOffsetStore
    /// 整首偏移变更计数：暂停时 currentTime 不动，靠它强制重算。
    @State var songOffsetRevision = 0

    // MARK: 调整态（T3.1）
    /// 调整目标行（nil = 不在调整态）。
    @State var adjustTargetIndex: Int?
    /// 调整范围：本行 / 整首。
    @State var adjustScope: LyricAdjustScope = .line
    /// 拖动预览增量（未提交；松手才写 store）。
    @State var adjustPreviewDelta: TimeInterval = 0
    /// 进入调整态前是否在播（退出时决定续播）。
    @State var adjustWasPlaying = false
    /// 当前循环试听区间（nil = 未试听）。
    @State var auditionRange: LyricAuditionRange?

    /// 歌词轴时间：音频时间 − 生效偏移（**本页唯一一次减法**）。
    /// 行级高亮、逐字填充、自动滚动都用它；`currentTime` 本身保持播放器音频轴不变。
    var lyricTime: TimeInterval {
        LyricOffsetResolution.lyricTime(
            currentTime: currentTime,
            offset: lyricOffsetStore.effectiveOffset
        )
    }

    /// 按两层偏移平移后的同步歌词（本页唯一取数入口；逐字 / 行判定 / 跟唱共用）。
    ///
    /// 固定顺序：先逐行（LyricLineOffsetStore），再整首（LyricSongOffsetStore）。
    var adjustedSyncedLyrics: [LyricsLine] {
        _ = lineOffsetRevision // 读一次：行偏移变化时强制重算
        _ = songOffsetRevision // 同上：整首偏移变化时强制重算
        let lineAdjusted = lineOffsetStore.adjustedLines(lyrics?.syncedLyrics ?? [], trackKey: trackKey)
        return songOffsetStore.adjustedLines(lineAdjusted, trackKey: trackKey)
    }

    /// 通知里的曲目键是否属于本页（空串 = 全量清空，一律刷新）。
    private func matchesOffsetTrack(_ changed: String?) -> Bool {
        guard let trackKey else { return false }
        guard let changed else { return true }
        return changed.isEmpty || changed == trackKey
    }

    var body: some View {
        ZStack {
            VStack(spacing: DesignTokens.space0) {
                if isLoading {
                    loadingView
                } else if let lyrics = lyrics {
                    if lyrics.isInstrumental {
                        instrumentalView
                    } else if !lyrics.syncedLyrics.isEmpty {
                        // 调整态：渲染带拖动预览的行（预览只影响显示，松手才落库）
                        syncedLyricsView(adjustDisplayLines(adjustedSyncedLyrics))
                    } else if !lyrics.plainLyrics.isEmpty {
                        plainLyricsView(DisplayScriptNormalizer.display(lyrics.plainLyrics))
                    } else {
                        noLyricsView
                    }
                } else {
                    noLyricsView
                }
            }
            .ignoresSafeArea() // 内容容器与背景同尺寸铺满全屏（顶部不再留 safe area 空白）

            // 跟唱模式：底部控制条（非跟唱隐藏）
            if karaoke.isKaraokeOn {
                VStack(spacing: DesignTokens.space0) {
                    Spacer()
                    KaraokeControlBar(lyrics: lyrics, lyricsLoading: isLoading)
                        .padding(.bottom, DesignTokens.space12)
                }
                .transition(.opacity)
            }
        }
        // 封面毛玻璃底：走「背景修饰器」接法（不能包 ZStack，否则整页被撑宽，见 f21a109）。
        // 原「不透明底色 + 媒体库光晕」整体作为装饰底节点原地保留：玻璃生效时由容器隐藏，
        // 关闭时逐像素回原样（见 ArtworkGlassScreenBackground）。
        // 用 `artworkGlassScreen`：视觉层同上，另把生效状态下发 —— 内容层的边缘渐隐据此让路。
        .artworkGlassScreen {
            ZStack {
                // 不透明底色：玻璃关闭时挡住宿主播放页封面（否则文字被下层封面干扰）
                Color(uiColor: .systemBackground)
                // 媒体库同款背景光晕（跟随设置主题色变化）
                ScreenSpecificBackgroundView(screen: .library)
            }
            .ignoresSafeArea()
        }
        .onAppear {
            // 跟唱控制器在内部用「音频时间 − lyricOffset」做跳句/句末判定，
            // 这里把同一生效偏移注入（只注入数值，本页不再参与它的减法）。
            karaoke.lyricOffset = lyricOffsetStore.effectiveOffset
            // 跟唱行注入用平移后的行（逐字 / 句末判定同一条时间轴）
            karaoke.setLyrics(adjustedSyncedLyrics)
            // 首次进入全屏歌词页：触发手势提示气泡（之后永不再现）
            withAnimation(.easeOut(duration: 0.3)) {
                showHint = HintCoordinator.showIfNeeded(.fullLyricsPage)
            }
        }
        .onChange(of: lyricOffsetStore.effectiveOffset) { _, offset in
            karaoke.lyricOffset = offset
        }
        // 行偏移变化（本页长按菜单写入）：重算并重新注入跟唱行
        .onReceive(NotificationCenter.default.publisher(for: .lyricLineOffsetDidChange)) { note in
            guard matchesOffsetTrack(note.object as? String) else { return }
            lineOffsetRevision += 1
            karaoke.setLyrics(adjustedSyncedLyrics)
        }
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            settings = DeleteSettings.load()
        }
        // 右滑关闭：跟手位移，达阈值/快速回甩滑出（Apple Music 风格）。
        // simultaneousGesture：ScrollView 可交互（pan 手势）时，pan 与关闭拖动互不取消——
        // 纵向滚动正常、右滑关闭仍可用。2026-10-12 起普通模式 ScrollView 也解禁可滚
        // （原仅跟唱模式可交互），两种模式共用同一 simultaneous 仲裁，行为一致。
        .offset(x: dragX)
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard value.translation.width > 0 else { return }
                    dragX = value.translation.width
                }
                .onEnded { value in
                    if PlayerDismissGesture.shouldDismissLyrics(
                        translation: value.translation.width,
                        predictedTranslation: value.predictedEndTranslation.width
                    ) {
                        // 由外层 transition（move trailing）负责滑出动画，从当前位置滑出
                        onClose()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragX = 0
                        }
                    }
                }
        )
        .animation(.easeInOut(duration: 0.2), value: karaoke.isKaraokeOn)
        // 调整态：底部面板（safe area 上方；只在本页调整态出现）
        .overlay(alignment: .bottom) {
            adjustPanelOverlay
        }
        .animation(.easeInOut(duration: 0.2), value: adjustTargetIndex)
        // 循环试听：复用现有 currentTime 驱动（不新增定时器）
        .onChange(of: lyricTime) { _, time in
            tickAudition(at: time)
        }
        // 切歌 / 页面关闭：兜底退出调整态（停止试听 + 复原播放）
        .onChange(of: trackKey) { _, _ in
            abortAdjustIfNeeded()
        }
        .onDisappear {
            abortAdjustIfNeeded()
        }
        // 进跟唱：调整面板会与跟唱条重叠 → 兜底退出
        .onChange(of: karaoke.isKaraokeOn) { _, isOn in
            if isOn {
                abortAdjustIfNeeded()
            }
        }
        // 整首偏移变化（面板 / 对齐 sheet 写入）：重算并重新注入跟唱行
        .onReceive(NotificationCenter.default.publisher(for: .lyricSongOffsetDidChange)) { note in
            guard matchesOffsetTrack(note.object as? String) else { return }
            songOffsetRevision += 1
            karaoke.setLyrics(adjustedSyncedLyrics)
        }
        // 首次进入的手势提示气泡：居中浮层（卡片自身不拦截卡片外区域）
        .overlay(alignment: .center) {
            if showHint {
                HintCardView(
                    title: Localized.hintFullLyricsTitle,
                    lines: [
                        Localized.hintFullLyricsLine1,
                        Localized.hintFullLyricsLine2,
                    ],
                    accentColor: accentColor,
                    onDismiss: {
                        withAnimation(.easeOut(duration: 0.3)) {
                            showHint = false
                        }
                    }
                )
                .padding(.horizontal, DesignTokens.space24)
            }
        }
        // 页面级双击：跟唱模式开关（挂在最外层 ZStack，全屏任意位置双击都触发）。
        // highPriorityGesture：优先于行单击识别——快速双击行 = 切换模式且不触发行跳转；
        // 单击（等双击窗口判定失败后）落到行的单击 = 跳转。控制条 Button 的触摸不经过本容器，不受影响。
        // 双击等待窗口约 0.3s（见 LyricTimingAdjustGesture.pageDoubleTapWindow）；行长按阈值
        // 0.5s 严格大于它，留出余量避免单击被行内长按手势误判为调整态。
        .highPriorityGesture(
            TapGesture(count: 2)
                .onEnded {
                    karaoke.toggleKaraokeMode()
                }
        )
    }
}

// MARK: - Preview

#Preview {
    LyricsView(
        lyrics: Lyrics(
            plainLyrics: "Sample lyrics\nLine 2\nLine 3",
            syncedLyrics: [
                LyricsLine(timestamp: 0, text: "Sample lyrics"),
                LyricsLine(timestamp: 5, text: "Line 2"),
                LyricsLine(timestamp: 10, text: "Line 3"),
            ],
            isInstrumental: false,
            source: .embedded
        ),
        currentTime: 6.0,
        isLoading: false,
        trackKey: nil,
        onClose: {}
    )
    .environment(KaraokeController.shared)
    .environment(LyricOffsetStore.shared)
}
