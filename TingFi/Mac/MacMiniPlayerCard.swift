//
//  MacMiniPlayerCard.swift
//  TingFi
//
//  桌面迷你播放器卡片（2026-12-09 从 MacDesktopWindowViews.swift 抽出，TingFiMac target only）。
//
//  两处消费方，视觉与交互保持同一份实现：
//  - 桌面浮窗：`MacMiniPlayerView` → `placement: .desktopWindow`（可拖整窗、带桌面歌词按钮）
//  - 菜单栏面板：`MacMenuBarNowPlayingView` → `placement: .menuBar`（固定宽 320、无桌面歌词按钮、不挂拖动）
//
//  口径：
//  - 卡片只读 `@Environment`（PlayerEngine / DesktopWindowsManager / AppServices /
//    \.appAccentColor / \.accessibilityReduceTransparency），不直连任何单例
//    （守 `ViewSharedSingletonContractTests`）；环境由两个装配点各自注入。
//  - 封面 / 标题点击 = 返回主窗，但卡片内**不直接调** `DesktopWindowsManager.showMainWindow`，
//    由消费方通过 `onOpenMainWindow` 决定（菜单栏面板还要顺手收起面板）。
//  - 布局细节与既有桌面迷你窗逐项一致（封面 76/60、space12 内边距、radius16、白 0.08 描边、
//    玻璃生效走 `MacWindowGlass`、否则 `.ultraThinMaterial` 回退）。
//

import AppKit
import SwiftUI

/// 迷你播放器卡片的宿主位置：只影响尺寸与两个可选控件，行为其余部分共用。
enum MacMiniPlayerPlacement {
    case desktopWindow
    case menuBar

    /// 封面边长（桌面 76 / 菜单栏 60）
    var coverSize: CGFloat {
        switch self {
        case .desktopWindow: 76
        case .menuBar: 60
        }
    }

    /// 桌面歌词按钮仅桌面浮窗提供（菜单栏面板明确去掉）
    var showsLyricsButton: Bool {
        switch self {
        case .desktopWindow: true
        case .menuBar: false
        }
    }

    /// 整窗拖动仅桌面浮窗需要（菜单栏面板不挂 WindowDragGesture）
    var showsDragGesture: Bool {
        switch self {
        case .desktopWindow: true
        case .menuBar: false
        }
    }

    /// 菜单栏面板固定宽度（避免切歌时标题区左右抖）；桌面浮窗随内容自适应
    var fixedWidth: CGFloat? {
        switch self {
        case .desktopWindow: nil
        case .menuBar: 320
        }
    }
}

struct MacMiniPlayerCard: View {
    let placement: MacMiniPlayerPlacement
    /// 点封面 / 标题时由宿主决定「返回主窗」的具体动作
    let onOpenMainWindow: () -> Void

    /// App 强调色（macOS 上 Color.accentColor 跟随系统而非 App tint，统一读环境值）
    @Environment(\.appAccentColor) private var appAccentColor
    @Environment(PlayerEngine.self) private var player
    /// 桌面浮窗管理器（歌词按钮点亮态 = isLyricVisible；批 5b 起由浮窗装配点注入，读属性追踪）
    @Environment(DesktopWindowsManager.self) private var desktopWindows
    /// 「封面毛玻璃背景」开关（键与默认值的唯一来源见 `PlayerGlassBackground`）
    @AppStorage(PlayerGlassBackground.storageKey) private var glassEnabled = PlayerGlassBackground.enabledByDefault
    /// 系统「降低透明度」：开启时回落 `.ultraThinMaterial` 原样
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// 封面来源（玻璃模式下模糊底的图；经浮窗装配点注入的 AppServices 取）
    @Environment(AppServices.self) private var services
    @State private var artwork: ArtworkImage?
    @State private var artworkTrackId: String?
    /// 空闲态「上次播放」占位（与主窗 / 设置窗 / sheet 同一口径）
    @State private var idlePlaceholder = MacIdlePlaceholderStore()
    /// 当前曲目歌手名（Track 无 artist 冗余字段，按 stableId 查库解析）
    @State private var artistName = ""
    /// 拖动进度条中的暂存值（松手才 seek）
    @State private var scrubValue: Double = 0
    @State private var scrubbing = false
    /// 本视图是否已在光标栈上压入 pointingHand（审计 L2：push/pop 成对健壮性）
    @State private var cursorPushed = false

    private var duration: TimeInterval {
        player.duration > 0 ? player.duration : 1
    }

    /// 玻璃底图展示曲目：真实播放优先，空闲回退「上次播放」占位（无封面由 MacWindowGlass 默认 logo 兜底）
    private var glassArtwork: MacWindowGlassArtwork.Selection? {
        MacWindowGlassArtwork.select(
            currentTrack: player.currentTrack,
            idleTrack: idlePlaceholder.display?.track
        )
    }

    /// 生效判定走唯一实现；默认 logo 兜底客观存在 ⇒ hasArtwork 传 true
    /// （与主窗 / 设置窗 / sheet 同口径）。
    private var glassActive: Bool {
        PlayerGlassBackground.isActive(
            isEnabled: glassEnabled,
            hasArtwork: true,
            reduceTransparency: reduceTransparency
        )
    }

    var body: some View {
        HStack(spacing: DesignTokens.space12) {
            // 封面（点击返回主窗——v2 迷你模式与主窗互斥，封面是返回出口；
            // hover 手型提示可点击）
            Button {
                // 低噪声唯一入口：封面就是返回主窗的出口。
                // 有这条 = 点击到了（剩下的是窗口解析/前置问题）；没有 = 手势根本没到按钮。
                AppLog.info(.ui, "ℹ️ mini artwork tapped")
                onOpenMainWindow()
            } label: {
                MacArtworkThumbnail(
                    track: player.currentTrack,
                    size: placement.coverSize,
                    cornerRadius: DesignTokens.radius8
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                updateCursor(hovering: hovering)
            }

            VStack(alignment: .leading, spacing: DesignTokens.space6) {
                // 标题 / 歌手（点击返回主窗，hover 手型同封面）
                Button {
                    onOpenMainWindow()
                } label: {
                    VStack(alignment: .leading, spacing: DesignTokens.space2) {
                        Text(player.currentTrack?.displayTitle ?? "mini_window_no_track".localized)
                            .font(.system(size: DesignTokens.font13, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(artistName)
                            .font(.system(size: DesignTokens.font12))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    updateCursor(hovering: hovering)
                }

                // 进度滑杆（0.25s 刷新；拖动中冻结值，松手 seek）
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Slider(
                        value: Binding(
                            get: { scrubbing ? scrubValue : min(player.playbackTime, duration) },
                            set: { scrubValue = $0 }
                        ),
                        in: 0 ... duration
                    ) { editing in
                        scrubbing = editing
                        if !editing {
                            let target = scrubValue
                            Task { @MainActor in await player.seek(to: target) }
                        }
                    }
                    .controlSize(.mini)
                    .disabled(player.currentTrack == nil)
                }

                HStack(spacing: DesignTokens.space12) {
                    controlButton("backward.fill", size: 15) {
                        Task { @MainActor in await player.previousTrack() }
                    }
                    controlButton(
                        player.isPlaying ? "pause.fill" : "play.fill",
                        size: 20,
                        accent: appAccentColor
                    ) {
                        if player.isPlaying {
                            player.pause()
                        } else {
                            player.play()
                        }
                    }
                    controlButton("forward.fill", size: 15) {
                        Task { @MainActor in await player.nextTrack() }
                    }
                    Spacer()
                    // 桌面歌词开关（点亮 = 歌词窗可见；只写设置，收敛在管理器）
                    if placement.showsLyricsButton {
                        controlButton(
                            "quote.bubble",
                            size: 14,
                            accent: desktopWindows.isLyricVisible ? appAccentColor : nil
                        ) {
                            desktopWindows.setMiniLyricsEnabled(!DeleteSettings.load().miniLyricsEnabled)
                        }
                        .help("mini_lyrics_enabled".localized)
                    }
                }
                .padding(.top, DesignTokens.space2)
            }
            Spacer(minLength: DesignTokens.space0)
        }
        .padding(DesignTokens.space12)
        // 拖动挂在卡片内部、`.compositingGroup()` / `.clipShape(...)` 之前（外层手势要穿过合成组/裁切才命中，实测收不到 WindowDragGesture）。
        // `.contentShape(Rectangle())` 让整张卡片（含留白）算命中区；普通 `.gesture` 下 Button / Slider 命中优先，不会被吞。
        // 菜单栏面板不挂拖动（拖菜单栏面板没有意义，且会干扰系统面板手势）。
        .contentShape(Rectangle())
        .modifier(MacMiniPlayerDragModifier(enabled: placement.showsDragGesture))
        // 玻璃生效 → 封面模糊底（同主窗 `MacWindowGlass`）；不生效 → 原 `.ultraThinMaterial` 圆角卡。
        .background {
            if glassActive {
                MacWindowGlass(artwork: artwork, cacheKey: artworkTrackId)
            } else {
                RoundedRectangle(cornerRadius: DesignTokens.radius16, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        // 圆角裁切提到内容根（背景 / 内容 / 描边一起裁，半径同 radius16）：`.compositingGroup()` 先合成一层再裁，
        // 否则毛玻璃层的 `.blur` / `.scaleEffect(1.15)` 越界部分从圆角外漏出（真机为「迷你窗变硬角」）。
        .compositingGroup()
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius16, style: .continuous))
        // 菜单栏面板固定宽度（桌面浮窗为 nil，随内容自适应）
        .frame(width: placement.fixedWidth)
        // 种子电台（T13）：菜单栏面板 / 桌面迷你窗也能以当前曲开始电台。
        .contextMenu {
            if let track = player.currentTrack {
                RadioMenuContent(track: track)
            }
        }
        .task(id: player.currentTrack?.stableId) {
            if let track = player.currentTrack {
                artistName = (try? LibraryReads.artistDisplayName(
                    forTrackStableId: track.stableId,
                    fallbackArtistId: track.artistId
                )) ?? ""
            } else {
                artistName = ""
            }
            await idlePlaceholder.refresh(currentTrack: player.currentTrack)
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            Task { await idlePlaceholder.refresh(currentTrack: player.currentTrack) }
        }
        .task(id: glassArtwork?.track.stableId) {
            await loadArtwork()
        }
        // 光标栈兜底（审计 L2）：面板 orderOut/视图卸载时 onHover(false) 可能不送达，不弹出则后续任意窗口都显示手型光标
        .onDisappear {
            updateCursor(hovering: false)
        }
        // Handoff（T12）：迷你窗/菜单栏面板可见 → 参与接力发布。
        .handoffSurface(.macMiniPlayer, isActive: player.currentTrack != nil)
        .handoffNoticeOverlay()
    }

    /// 拉取展示曲目封面（切歌 / 占位变化后旧结果丢弃）——与设置窗 / sheet 同一路径。
    private func loadArtwork() async {
        guard let selection = glassArtwork else {
            artwork = nil
            artworkTrackId = nil
            return
        }
        let track = selection.track
        let gate = TrackScopedResultGate(trackId: track.stableId)
        let image = await services.artworkManager.getArtwork(for: track)
        guard gate.accepts(currentTrackId: glassArtwork?.track.stableId) else { return }
        artwork = image
        artworkTrackId = gate.trackId
    }

    /// hover 手型光标（审计 L2）：用标志记录栈上是否有本视图压入的一项，
    /// 保证 push/pop 严格成对（重复 hover(true) / 孤立 hover(false) 都不会失衡）。
    private func updateCursor(hovering: Bool) {
        if hovering, !cursorPushed {
            NSCursor.pointingHand.push()
            cursorPushed = true
        } else if !hovering, cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }

    private func controlButton(
        _ systemImage: String,
        size: CGFloat,
        accent: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(CachedFont.system(size: size))
                .foregroundColor(accent ?? .secondary)
                .frame(width: 30, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 可选整窗拖动

/// 桌面浮窗才挂「拖整窗」手势；菜单栏面板不挂。
private struct MacMiniPlayerDragModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.macWindowDragGesture()
        } else {
            content
        }
    }
}
