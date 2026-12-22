//
//  MacSheetGlass.swift
//  TingFi
//  TingFiMac target only.
//
//  sheet 页统一玻璃底（唯一入口，2026-11-24）。
//
//  为什么需要单独一层：sheet 在 macOS 上是**独立 NSWindow**，主窗 / 设置窗那层
//  封面模糊底（`MacWindowGlass`）与环境值（`macWindowGlassActive`）都下不来。
//  每个 sheet 的内容根挂一次 `macSheetGlass()` 即可：
//    ① 玻璃层用 `.background`（**不许**用 ZStack 根兄弟层：根插层会改几何提案 → 整页重排）；
//    ② 窗口透明：SwiftUI 侧 `.presentationBackground` + AppKit 兜底（只动 isOpaque / backgroundColor，
//       逐项还原；不碰 styleMask / frame / toolbar / titlebar）；
//    ③ 注入 `macWindowGlassActive`，让页内 List / Table 的 `.macGlassListBackground()` 让路；
//       **不覆盖** `macSettingsGlassActive`（设置窗来源的 sheet 要保留继承值）；
//    ④ 跟随当前曲目拉封面（切歌丢弃旧结果，路径与设置窗 `MacSettingsWindowGlass` 同一份）。
//
//  开关关闭 / 开「降低透明度」→ 不加层、不动窗口属性，逐像素还原现状。
//
//  ⚠️ **自去重**（2026-11-24 maintainer 裁决）：呈现处若已套 `macSettingsGlassScene()`
//     （回收区 / 批量刮削的设置入口 / EQ 设置及其子 sheet），同一窗口里已经有一层
//     `MacWindowGlass` + 窗口接管 → 本修饰器**自动让位**，绝不叠第二层；
//     主窗入口的 sheet（`macSettingsGlassActive` 默认 false）照常铺层。
//  生效判据只有一处：`PlayerGlassBackground.isActive`（本文件不另写条件）。
//

import AppKit
import SwiftUI

// MARK: - sheet 内列表让路（双来源）

/// sheet 可能由**主窗**或**设置窗**弹出，任一来源的玻璃生效都要清掉 List / Form / Table
/// 自带的系统底色。语义与 `macGlassListBackground` / `macSettingsGlassListBackground`
/// 完全相同（都只是 `scrollContentBackground`），差别只在判据取两个键的并集——
/// 供「两个入口共用同一个视图」的 sheet 使用（例：同步面板 / 批量刮削进度）。
struct MacSheetGlassListBackground: ViewModifier {
    @Environment(\.macWindowGlassActive) private var windowActive
    @Environment(\.macSettingsGlassActive) private var settingsActive

    func body(content: Content) -> some View {
        content.scrollContentBackground(windowActive || settingsActive ? .hidden : .automatic)
    }
}

// MARK: - sheet 玻璃作用域环境值

private struct MacSheetGlassActiveKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// 当前窗口是否已由 `MacSheetGlass` 铺玻璃（窗内自去重：内容根残留的 `.macSheetGlass()` 自动让位）。
    var macSheetGlassActive: Bool {
        get { self[MacSheetGlassActiveKey.self] }
        set { self[MacSheetGlassActiveKey.self] = newValue }
    }
}

// MARK: - 主修饰器

struct MacSheetGlass: ViewModifier {
    /// 作为统一呈现入口（`macGlassSheet` / `macGlassPopover`）的内容根时置 true：
    /// 嵌套 sheet 是独立窗口，不能继承上层 sheet 的 `macSheetGlassActive` 而静默让位。
    var isPresentationRoot: Bool = false
    /// 「封面毛玻璃背景」开关（键与默认值的唯一来源见 `PlayerGlassBackground`）
    @AppStorage(PlayerGlassBackground.storageKey) private var glassEnabled = PlayerGlassBackground.enabledByDefault
    /// 系统「降低透明度」：开启时回落原样
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// 呈现处是否已铺设置窗玻璃场景（`macSettingsGlassScene` 注入 `macSettingsGlassActive`）
    @Environment(\.macSettingsGlassActive) private var settingsSceneActive
    /// 当前窗口是否已由另一个 `MacSheetGlass`（内容根手写调用 / 上层 sheet 继承）铺过玻璃
    @Environment(\.macSheetGlassActive) private var sheetSceneActive
    /// 当前曲目（玻璃底的封面来源）
    @Environment(PlayerEngine.self) private var player
    @Environment(AppServices.self) private var services

    @State private var artwork: ArtworkImage?
    @State private var artworkTrackId: String?
    /// 空闲态「上次播放」占位（与主窗 / 设置窗同一口径）
    @State private var idlePlaceholder = MacIdlePlaceholderStore()

    /// 玻璃底图展示曲目：真实播放优先，空闲回退「上次播放」占位
    private var glassArtwork: MacWindowGlassArtwork.Selection? {
        MacWindowGlassArtwork.select(
            currentTrack: player.currentTrack,
            idleTrack: idlePlaceholder.display?.track
        )
    }

    /// 生效判定 = 唯一实现 + **自去重**：
    /// - 开关 / 降低透明度仍只问 `PlayerGlassBackground.isActive`（sheet 无「无封面」前置，
    ///   hasArtwork 传 true，与设置窗同口径）；
    /// - 再与「呈现处已有设置窗玻璃场景」取反——同一窗口只允许一层玻璃。
    private var isActive: Bool {
        !settingsSceneActive
            && (isPresentationRoot || !sheetSceneActive)
            && PlayerGlassBackground.isActive(
                isEnabled: glassEnabled,
                hasArtwork: true,
                reduceTransparency: reduceTransparency
            )
    }

    func body(content: Content) -> some View {
        // 首帧同步 seed（见 `GlassArtworkSeed`）：`.task` 还没跑出结果前先用内存缓存里的封面，
        // 避免 `MacWindowGlass` 先画一帧无图黑底（sheet 打开瞬间的「深灰一闪」）。
        let seed = GlassArtworkSeed.resolve(
            loaded: artwork,
            loadedTrackId: artworkTrackId,
            track: glassArtwork?.track,
            services: services
        )
        return content
            .background {
                if isActive {
                    MacWindowGlass(artwork: seed?.artwork ?? artwork, cacheKey: seed?.cacheKey ?? artworkTrackId)
                }
            }
            // 非玻璃时用 SwiftUI 的默认 presentation 背景样式（`.background`），语义等价于「不覆盖」。
            .presentationBackground(
                isActive ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.background)
            )
            // AppKit 兜底：sheet 窗口自身透明（只动 isOpaque / backgroundColor，卸载 / 关开关逐项还原）
            .background { MacSheetWindowTransparency(active: isActive) }
            // 页内 List / Table 让路（设置窗来源的 `macSettingsGlassActive` 继承值原样保留）
            .environment(\.macWindowGlassActive, isActive)
            // 窗内自去重：残留的手写 `.macSheetGlass()` 看到本窗口已铺玻璃即让位（只生效一层）
            .environment(\.macSheetGlassActive, isActive)
            // 空闲占位解析（无 currentTrack 时玻璃用「上次播放」封面；与主窗同一 store）
            .task(id: player.currentTrack?.stableId) {
                await idlePlaceholder.refresh(currentTrack: player.currentTrack)
            }
            .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
                Task { await idlePlaceholder.refresh(currentTrack: player.currentTrack) }
            }
            // 跟随展示曲目切歌拉封面（切歌后旧结果丢弃，见 `loadArtwork`）
            .task(id: glassArtwork?.track.stableId) {
                await loadArtwork()
            }
    }

    /// 拉取展示曲目封面（切歌 / 占位变化后旧结果丢弃）——与 `MacSettingsWindowGlass.loadArtwork()` 同一路径。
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
}

extension View {
    /// sheet 内容根的玻璃底（唯一入口，含窗口透明与列表让路环境值）。
    func macSheetGlass() -> some View {
        modifier(MacSheetGlass())
    }

    /// 独立窗口（歌单窗口等非主窗 / 非设置窗场景）整窗玻璃唯一入口：
    /// 与设置窗同一套配方（`MacWindowGlass` + `MacSettingsWindowGlass` 窗口接管 + 首帧 seed），
    /// 开关关 / 降低透明度时逐项还原；`MacSettingsGlassScene` 注入 `macSettingsGlassActive`，
    /// 窗内列表用 `.macSheetGlassListBackground()` 让路。
    func macGlassWindowScene() -> some View {
        modifier(MacSettingsGlassScene())
    }
}

// MARK: - 首帧封面 seed（sheet / 设置窗共用）

/// 玻璃底「打开瞬间」的同步封面 seed。
///
/// `MacWindowGlass` 的封面来自 `.task` 异步加载：第一帧 `artwork == nil`，
/// `ArtworkBlurBackground` 露出的黑底就是用户看到的「打开瞬间深灰一闪」。
/// 这里按**当前曲目**同步查一次内存缓存（主窗正在显示同一首歌时必有），
/// 让玻璃第一帧就带上封面。
///
/// 为什么放在本文件：sheet 与设置窗两处逻辑完全一致，只保留这一份实现，
/// 不各写一套（同一语义两处手工维护是本项目反复踩过的坑）。
enum GlassArtworkSeed {
    /// 返回与当前曲目对应的（封面, 缓存键）；没有可用封面时返回 nil。
    ///
    /// - `loaded` / `loadedTrackId`：视图自己已加载的状态，曲目一致时优先用它；
    /// - 曲目不一致（刚切歌、`.task` 还没回来）时**不**把旧图当新图返回，
    ///   交给调用方回落到原来的「旧图 + 旧键」，切歌作废判定（stableId 比对）不变。
    @MainActor
    static func resolve(
        loaded: ArtworkImage?,
        loadedTrackId: String?,
        track: Track?,
        services: AppServices
    ) -> (artwork: ArtworkImage, cacheKey: String)? {
        guard let track else { return nil }
        if let loaded, loadedTrackId == track.stableId {
            return (loaded, track.stableId)
        }
        guard let cached = services.artworkManager.memoryCache.object(forKey: track.stableId as NSString) else {
            return nil
        }
        return (cached, track.stableId)
    }
}

// MARK: - 窗口透明（AppKit 兜底）

/// 把 sheet 宿主窗口设成透明，让 `MacWindowGlass` 那层模糊底真正透出来。
/// 只动两项窗口属性（isOpaque / backgroundColor），逐项记录原值；
/// 关开关 / 离开窗口 / 卸载时还原。不碰 styleMask / frame / toolbar / titlebar。
private struct MacSheetWindowTransparency: NSViewRepresentable {
    let active: Bool

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        // 进树前先记下生效状态：窗口一出现（`viewDidMoveToWindow`）就接管，
        // 不等下一轮 `updateNSView`——那之前的帧还是系统 sheet 默认不透明底。
        view.apply(active: active)
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.apply(active: active)
    }

    static func dismantleNSView(_ view: HostView, coordinator: ()) {
        view.restore()
    }

    final class HostView: NSView {
        /// 最近一次收到的生效状态（窗口晚于视图到达时补一次）
        private var pendingActive = false
        private weak var appliedWindow: NSWindow?
        private var originalIsOpaque: Bool?
        private var originalBackgroundColor: NSColor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // 离开窗口（关 sheet / 换宿主）：先还原，别把透明留在别的窗口上
            guard window != nil else {
                restore()
                return
            }
            apply(active: pendingActive)
        }

        func apply(active: Bool) {
            pendingActive = active
            guard let window else { return }
            guard active else {
                restore()
                return
            }
            // 换窗口前先把旧窗口还原，避免属性残留
            if appliedWindow !== window {
                restore()
                appliedWindow = window
                originalIsOpaque = window.isOpaque
                originalBackgroundColor = window.backgroundColor
            }
            window.isOpaque = false
            window.backgroundColor = .clear
        }

        func restore() {
            if let window = appliedWindow {
                if let originalIsOpaque {
                    window.isOpaque = originalIsOpaque
                }
                window.backgroundColor = originalBackgroundColor
            }
            appliedWindow = nil
            originalIsOpaque = nil
            originalBackgroundColor = nil
        }
    }
}
