//
//  LyricsView+LyricsContent.swift
//  TingFi
//
//  全屏歌词页**正文渲染**：同步歌词滚动视图（逐行排版、距离分级字号 / 颜色 / 透明度）、
//  纯文本歌词视图、活动行自动滚动。
//
//  2026-09-21 从 LyricsView.swift 原样搬出（纯搬家，无逻辑变更）。同族文件：
//    · Views/Player/LyricsView.swift             — 视图壳：stored property + `body` 装配 + `#Preview`
//    · Views/Player/LyricsView+EmptyStates.swift — 加载中 / 纯音乐 / 无歌词 占位视图
//
// target: ios-only（LyricsView 分片：消费端全在 iOS；Mac 侧为 MacLyricsView）
//

import SwiftUI

extension LyricsView {
    // MARK: - Synced Lyrics

    /// 分片：跨文件可见（原 private）
    func syncedLyricsView(_ lines: [LyricsLine]) -> some View {
        GeometryReader { geometry in
            // 占位：优先用高亮行**实测高度**（含 padding / 译文 / 罗马音）；测量前回落档位公式
            let centerInset = measuredInset ?? LyricsCenterMetrics.topInset(
                viewportHeight: geometry.size.height,
                rowHalfHeight: LyricsCenterMetrics.rowHalfHeight(
                    emphasis: 1.0,
                    karaoke: karaoke.isKaraokeOn,
                    fontScale: 1.0
                )
            )
            ScrollViewReader { proxy in
                ZStack {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: DesignTokens.space0) {
                            // 上下等距撑开 → 高亮行视觉中心 = 视口垂直中心（占位按当前档位行高算）
                            Spacer()
                                .frame(height: centerInset)

                            // 每次 body 求值只算一次 activeIndex，isActive/distance 变 O(1) 查表
                            // （替代逐行全量遍历 + distanceFromActive 每行 O(n) 遍历）。
                            // 行列表保持 VStack：歌词行数通常 < 300，全量渲染开销可控；
                            // LazyVStack 下 scrollTo 未实例化行有已知失败风险，自动滚动可靠性优先。
                            let activeIndex = LyricTiming.activeLineIndex(time: lyricTime, in: lines)
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                let isActive = activeIndex == index
                                let distance = activeIndex.map { abs(index - $0) } ?? 99

                                lyricLineView(
                                    line: line,
                                    isActive: isActive,
                                    distance: distance,
                                    index: index,
                                    viewportHeight: geometry.size.height
                                )
                            }

                            Spacer()
                                .frame(height: centerInset)
                        }
                    }
                    // 调整态禁用滚动（竖向拖动只用来调时间轴）
                    .scrollDisabled(adjustTargetIndex != nil)
                    .coordinateSpace(name: LyricsCenterMetrics.coordinateSpaceName)
                    // 手动滚动检测：普通模式手动滚动 → 暂停自动跟随（画面不再被自动拉回）。
                    // 用 onScrollPhaseChange（iOS 18+）：tracking / interacting / decelerating 仅由
                    // 用户发起；程序化 proxy.scrollTo 是 .animating —— 故自动滚动不会误判成手动。
                    // 跟唱模式不介入本状态（行为不变，见需求 4）。
                    .onScrollPhaseChange { _, newPhase in
                        guard !karaoke.isKaraokeOn else { return }
                        switch newPhase {
                        case .tracking, .interacting, .decelerating:
                            if isFollowing { isFollowing = false }
                            if !isScrollActive { isScrollActive = true }
                        case .idle:
                            // 停止滚动：把「已跟到行号基线」同步为当时当前行 —— 此后仅当再换句
                            // （activeIndexChanged）才回中（严格口径，见 LyricsFollowPolicy）。
                            // 仅当此前确实在手滚中（true→false）才同步，程序化 scrollTo 的 .idle 不误触。
                            if isScrollActive {
                                isScrollActive = false
                                lastScrolledIndex = LyricTiming.activeLineIndex(time: lyricTime, in: lines)
                            }
                        default:
                            break
                        }
                    }

                    // 边缘渐隐：跟随「封面玻璃是否在铺」自行让路（见 LyricsEdgeFade）
                    LyricsEdgeFade()
                }
                // 手动滚动暂停跟随后浮出的「回到当前行」按钮（仅普通模式）：
                // 点它恢复自动跟随并立刻把当前行滚回中央
                .overlay(alignment: .bottom) {
                    if !karaoke.isKaraokeOn, !isFollowing {
                        backToCurrentLineButton(
                            lines: lines,
                            proxy: proxy,
                            viewportHeight: geometry.size.height
                        )
                        .padding(.bottom, DesignTokens.space32)
                        .transition(.opacity)
                    }
                }
                .onChange(of: lyricTime) { _, _ in
                    updateActiveLineAndScroll(
                        for: lines,
                        in: proxy,
                        viewportHeight: geometry.size.height
                    )
                }
                // 切歌 / 歌词变化：恢复自动跟随（需求 3）
                .onChange(of: lines) { _, _ in
                    isFollowing = true
                }
                // 进入 / 退出跟唱：恢复自动跟随（退出后普通模式继续跟随；进入后跟唱语义不变）
                .onChange(of: karaoke.isKaraokeOn) { _, _ in
                    isFollowing = true
                }
                .onAppear {
                    updateActiveLineAndScroll(
                        for: lines,
                        in: proxy,
                        viewportHeight: geometry.size.height
                    )
                }
                // 尺寸变化（旋转 / 分屏 / sheet 高度）：任何变化都重锚回中心
                .onChange(of: geometry.size) { _, _ in
                    reanchorActiveLine(
                        for: lines,
                        in: proxy,
                        viewportHeight: geometry.size.height
                    )
                }
            }
        }
    }

    /// 行内几何探针：写入实测偏移（落定后重锚判定）。
    private func recordCenter(
        _ rowProxy: GeometryProxy,
        viewportHeight: CGFloat,
        isActive: Bool
    ) {
        guard isActive else { return }
        // 实测整行 frame（含 padding / 译文 / 罗马音）：占位与诊断都用它
        let frame = rowProxy.frame(in: .named(LyricsCenterMetrics.coordinateSpaceName))
        centerProbe.delta = frame.midY - viewportHeight / 2
        centerProbe.rowHeight = frame.height
    }

    /// 一行的视觉全部在 LyricsLineRow（真机与演示共用）；这里只加 id / 居中探针 / 点按。
    private func lyricLineView(
        line: LyricsLine,
        isActive: Bool,
        distance: Int,
        index: Int,
        viewportHeight: CGFloat
    ) -> some View {
        // 阅读态（用户拍板 2026-10-12）：普通模式用户手动滚动后，整页关距离分级「灰度」+ 正常字号，
        // 直到回中（isFollowing 恢复 true）。跟唱模式不受影响（reading 恒 false）。
        let reading = !karaoke.isKaraokeOn && !isFollowing
        let isAdjustTarget = adjustTargetIndex == index
        return LyricsLineRow(
            line: line,
            isActive: isActive,
            distance: distance,
            karaokeOn: karaoke.isKaraokeOn,
            reading: reading,
            time: lyricTime,
            showRoman: settings.lyricShowRoman,
            abLoop: karaoke.abLoop,
            index: index
        )
        .id(index)
        .background(
            GeometryReader { rowProxy in
                Color.clear
                    .onAppear {
                        recordCenter(rowProxy, viewportHeight: viewportHeight, isActive: isActive)
                    }
                    .onChange(
                        of: rowProxy.frame(in: .named(LyricsCenterMetrics.coordinateSpaceName)).midY
                    ) { _, _ in
                        recordCenter(rowProxy, viewportHeight: viewportHeight, isActive: isActive)
                    }
                    // 刚成为高亮行这一拍也测一次（只靠 midY 变化会漏掉「行身份切换」）
                    .onChange(of: isActive) { _, active in
                        guard active else { return }
                        recordCenter(rowProxy, viewportHeight: viewportHeight, isActive: true)
                    }
            }
        )
        // 调整态：目标行 accent 胶囊高亮，其余行降透明度（聚焦）
        .background {
            if isAdjustTarget {
                Capsule(style: .continuous)
                    .fill(accentColor.opacity(0.16))
                    .padding(.horizontal, DesignTokens.space12)
            }
        }
        .opacity(adjustTargetIndex == nil || isAdjustTarget ? 1 : 0.5)
        // 单击行：跟唱模式 = 跳转 / 等选终点 = 设 B（决策在 KaraokeController.clickLine）；
        // 普通模式 = 跳到该行播放（KaraokeController.seekToLyricLine）并恢复自动跟随。
        // 调整态 = 切换目标行（不 seek、不退出调整态）。
        // 页面级双击（进跟唱）是 highPriorityGesture，仍优先——单击等双击判定失败后才触发。
        .contentShape(Rectangle())
        .onTapGesture {
            if adjustTargetIndex != nil {
                adjustTargetIndex = index
                adjustPreviewDelta = 0
            } else if karaoke.isKaraokeOn {
                karaoke.clickLine(index: index)
            } else {
                isFollowing = true
                lastScrolledIndex = nil // 强制下一次 tick 重新滚到当前行（含点当前行的情况）
                karaoke.seekToLyricLine(index)
            }
        }
        // 普通模式：长按 0.5s 拾起（LyricTimingAdjustGesture.enterHoldDuration）→ 竖向拖动微调（T3.1）
        .modifier(
            LyricTimingDragGestureModifier(
                index: index,
                isEnabled: !karaoke.isKaraokeOn && trackKey != nil,
                onBegin: { enterAdjustMode(at: $0) },
                onDrag: { handleAdjustDrag(index: $0, translation: $1) },
                onEnd: { commitAdjustDrag(index: $0, translation: $1) }
            )
        )
        // 跟唱模式保留旧的四档菜单作兜底（面板会与跟唱条重叠，故不进入调整态）
        .modifier(
            ConditionalContextMenuModifier(isEnabled: karaoke.isKaraokeOn) {
                lineOffsetMenu(for: index)
            }
        )
    }

    // MARK: - 逐行微调菜单（T3）

    /// 长按菜单：显示该行当前偏移并提供四档微调 + 归零。
    /// 无曲目键（无当前曲 / 预览）时不提供任何项（菜单不出现）。
    @ViewBuilder
    func lineOffsetMenu(for index: Int) -> some View {
        if let trackKey,
           let lines = lyrics?.syncedLyrics,
           lines.indices.contains(index) {
            let key = lineOffsetStore.lineKeys(for: lines)[index]
            let current = lineOffsetStore.offset(trackKey: trackKey, line: key)
            Text("lyrics_offset".localized + " " + LyricLineOffsetResolution.formatted(current))
            Divider()
            Button("−0.5s") { applyLineOffset(-0.5, trackKey: trackKey, line: key) }
            Button("−0.1s") { applyLineOffset(-0.1, trackKey: trackKey, line: key) }
            Button("+0.1s") { applyLineOffset(0.1, trackKey: trackKey, line: key) }
            Button("+0.5s") { applyLineOffset(0.5, trackKey: trackKey, line: key) }
            Button("lyrics_offset_reset".localized) {
                lineOffsetStore.setOffset(0, trackKey: trackKey, line: key)
            }
        }
    }

    /// 写一行偏移（nudge = 在当前值上加减；存储层已做 0.1s 量化与 ±5s 夹紧）。
    private func applyLineOffset(_ delta: TimeInterval, trackKey: String, line: LyricLineOffsetKey) {
        lineOffsetStore.nudge(delta, trackKey: trackKey, line: line)
    }

    // MARK: - Plain Lyrics

    /// 分片：跨文件可见（原 private）
    func plainLyricsView(_ text: String) -> some View {
        // 容器已铺满全屏（ignoresSafeArea）：顶部手动补偿状态栏高度，文字不被遮挡
        GeometryReader { geometry in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: DesignTokens.space0) {
                    // 顶部 padding（状态栏高度 + 内容间距）
                    Spacer()
                        .frame(height: geometry.safeAreaInsets.top + 24)

                    Text(text)
                        .font(.system(size: DesignTokens.font17, weight: .medium))
                        .foregroundColor(.primary.opacity(0.9))
                        .lineSpacing(10)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DesignTokens.space32)
                        .padding(.vertical, DesignTokens.space16)

                    // Bottom padding
                    Spacer()
                        .frame(height: 40)
                }
            }
        }
    }

    // MARK: - Helper Methods

    private func updateActiveLineAndScroll(
        for lines: [LyricsLine],
        in proxy: ScrollViewProxy,
        viewportHeight: CGFloat,
        force: Bool = false
    ) {
        // AB 等选终点（b == nil）：关闭自动滚动，让用户手动滚动找 B 句（用户拍板 2026-08-29）
        if karaoke.isKaraokeOn, let ab = karaoke.abLoop, ab.b == nil { return }
        guard let activeIndex = LyricTiming.activeLineIndex(time: lyricTime, in: lines) else { return }
        // 「阅读态 → 回中」判据（唯一事实源：LyricsFollowPolicy）：停止手动滚动后到「下一句」才恢复
        // 自动跟随（用户拍板 2026-10-12）。不在此自写布尔表达式（形状契约测试防第二实现）。
        if LyricsFollowPolicy.shouldResumeFollow(
            isKaraoke: karaoke.isKaraokeOn,
            isFollowing: isFollowing,
            isScrollActive: isScrollActive,
            activeIndexChanged: activeIndex != lastScrolledIndex
        ) {
            isFollowing = true
        }
        // 普通模式手动滚动后暂停跟随：不自动拉回（用户拍板 2026-10-12）。
        // force=true（「回到当前行」按钮）绕过该暂停，重新跟随并滚回当前行。
        if !karaoke.isKaraokeOn, !isFollowing, !force { return }
        guard force || activeIndex != lastScrolledIndex else { return }
        lastScrolledIndex = activeIndex
        // ① 立刻带 spring 滚过去：与字号 / padding 动画同步起势（平滑推进）。
        withAnimation(
            .interpolatingSpring(
                mass: 1.0,
                stiffness: 170,
                damping: 25,
                initialVelocity: 0
            )
        ) {
            proxy.scrollTo(activeIndex, anchor: .center)
        }
        // ② 落定后重锚（0.45s / 0.90s）：padding 逐帧插值使行高在动画中变化，
        //    首次 scrollTo 按当时布局算偏移 → 只在实测偏移超容差时补滚（无偏差完全不动）。
        scheduleSettleReanchor(proxy: proxy, index: activeIndex, viewportHeight: viewportHeight)
    }

    /// 动画落定后的幂等重锚：0.45s / 0.90s 各先用实测行高刷新占位，再按需补滚（index 幂等）。
    /// 补滚不带 `withAnimation` → 同一 index 的重复 scrollTo 无可见位移。
    private func scheduleSettleReanchor(proxy: ScrollViewProxy, index: Int, viewportHeight: CGFloat) {
        for delay in LyricsCenterMetrics.settleReanchorDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                refreshInsetThenReanchor(proxy: proxy, index: index, viewportHeight: viewportHeight)
            }
        }
    }

    /// 重锚前先用高亮行**实测高度**刷新占位；占位或偏差任一变过才滚动（同一拍：先占位、后滚动）。
    private func refreshInsetThenReanchor(proxy: ScrollViewProxy, index: Int, viewportHeight: CGFloat) {
        let insetChanged = refreshMeasuredInset(viewportHeight: viewportHeight)
        let offCenter = abs(centerProbe.delta ?? 0) > LyricsCenterMetrics.settleReanchorTolerance
        guard insetChanged || offCenter else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    /// 用实测行高算占位 `max(viewport/2 - rowH/2, 0)`；|Δ| ≤ 0.5pt 不写（防抖）。返回是否写入。
    @discardableResult
    private func refreshMeasuredInset(viewportHeight: CGFloat) -> Bool {
        guard let rowHeight = centerProbe.rowHeight else { return false }
        let inset = max(viewportHeight / 2 - rowHeight / 2, 0)
        let fallbackHalf = LyricsCenterMetrics.rowHalfHeight(
            emphasis: 1.0,
            karaoke: karaoke.isKaraokeOn,
            fontScale: 1.0
        )
        let current = measuredInset
            ?? LyricsCenterMetrics.topInset(viewportHeight: viewportHeight, rowHalfHeight: fallbackHalf)
        guard abs(inset - current) > LyricsCenterMetrics.settleReanchorTolerance else { return false }
        measuredInset = inset
        return true
    }

    /// 视口尺寸变化（旋转 / 分屏 / sheet 高度）：无动画重锚回中心（拖动中每 tick 都跟得上）。
    private func reanchorActiveLine(
        for lines: [LyricsLine],
        in proxy: ScrollViewProxy,
        viewportHeight: CGFloat
    ) {
        if karaoke.isKaraokeOn, let ab = karaoke.abLoop, ab.b == nil { return }
        guard let activeIndex = LyricTiming.activeLineIndex(time: lyricTime, in: lines) else { return }
        if !karaoke.isKaraokeOn, !isFollowing { return }
        // 视口变了：用实测行高重算占位（有变化才写，写入后下一拍滚动才按新布局算）
        _ = refreshMeasuredInset(viewportHeight: viewportHeight)
        DispatchQueue.main.async {
            proxy.scrollTo(activeIndex, anchor: .center)
        }
        // 再补一拍（+0.05s）：padding / 换行会让布局有第二跳
        DispatchQueue.main.asyncAfter(deadline: .now() + LyricsCenterMetrics.settleCorrectionDelay) {
            proxy.scrollTo(activeIndex, anchor: .center)
        }
    }

    /// 「回到当前行」按钮：恢复自动跟随并立刻把当前行滚回中央（普通模式手动滚动后浮出）
    private func backToCurrentLineButton(
        lines: [LyricsLine],
        proxy: ScrollViewProxy,
        viewportHeight: CGFloat
    ) -> some View {
        Button {
            isFollowing = true
            updateActiveLineAndScroll(
                for: lines,
                in: proxy,
                viewportHeight: viewportHeight,
                force: true
            )
        } label: {
            HStack(spacing: DesignTokens.space4) {
                Image(systemName: "arrow.down.to.line.compact")
                Text(Localized.backToCurrentLine)
            }
            .lyricsCapsuleButtonChrome()
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 边缘渐隐（贴合不透明底色；玻璃生效时让路）

/// 同步歌词上下边缘的渐隐。
///
/// 色值取的是**不透明**系统底色（浅色即白）：只在「装饰底 = systemBackground + 光晕」上成立，
/// 让歌词边缘柔和融入底色。封面毛玻璃生效时底色是模糊封面且一路铺到屏幕边缘，
/// 这层白渐变就成了盖在歌纸上的第二层白雾（2026-11-23 真机：底部约 1/6 发白），
/// 故此时整层不铺 —— 玻璃自己就是连续底，文字对比度由雾面保证。
///
/// 读环境值必须发生在**子视图**内：artworkGlassScreen 修饰器落在 LyricsView 的 body 里，
/// 只对它返回的子树生效，LyricsView 自身的 @Environment 读不到（取到的是外层环境）。
private struct LyricsEdgeFade: View {
    @Environment(\.isArtworkGlassActive) private var isArtworkGlassActive

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            LinearGradient(
                gradient: Gradient(colors: [
                    Color(uiColor: .systemBackground).opacity(0.95),
                    Color(uiColor: .systemBackground).opacity(0.7),
                    Color(uiColor: .systemBackground).opacity(0.3),
                    Color.clear,
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 150)

            Spacer()

            LinearGradient(
                gradient: Gradient(colors: [
                    Color.clear,
                    Color(uiColor: .systemBackground).opacity(0.3),
                    Color(uiColor: .systemBackground).opacity(0.7),
                    Color(uiColor: .systemBackground).opacity(0.95),
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 150)
        }
        .allowsHitTesting(false)
        .opacity(isArtworkGlassActive ? 0 : 1)
    }
}
