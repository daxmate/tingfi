import SwiftUI

struct ContentView: View {
    @Environment(AppCoordinator.self) private var appCoordinator
    @Environment(AppServices.self) private var services
    @Environment(LibraryIndexer.self) private var libraryIndexer
    /// 动作结果反馈（唯一入口见 Views/Shared/ActionFeedback.swift）
    @Environment(ActionFeedbackCenter.self) private var actionFeedback
    /// 封面取色（T11）：跟随开关开着且取色成功时，强调色跟随当前曲目封面。
    @Environment(ArtworkAccentCenter.self) private var artworkAccentCenter

    @State private var tracks: [Track] = []
    @State private var selectedTab = 0
    @State private var refreshTimer: Timer?
    @State private var showTutorial = false
    @State private var showWhatsNew = false
    @State private var showPlaylistManagement = false
    @State private var showSettings = false
    @State private var settings = DeleteSettings.load()
    /// 语言选择（设置 → 外观 → 语言）：变化时重建主内容视图树
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = ""

    var body: some View {
        mainContent
            .background(.clear)
            .accentColor(accentColor)
            // App 强调色环境值（iOS 唯一注入点，2026-09-15 I1）：值来自 8 色 iOS 名单
            // `IOSAppearance`（输入 = 唯一配色字段 `settings.accentColorName`，2026-09-17 字段层收口）；
            // 视图统一读 @Environment(\.appAccentColor)，不再直读 settings。
            .environment(\.appAccentColor, accentColor)
            .onAppear {
                AppearanceResolver.apply(forceDark: settings.forceDarkMode)
            }
            .modifier(LifecycleModifier(
                appCoordinator: appCoordinator,
                libraryIndexer: libraryIndexer,
                refreshTimer: $refreshTimer,
                showTutorial: $showTutorial,
                showWhatsNew: $showWhatsNew,
                onRefresh: refreshLibrary
            ))
            .modifier(SheetModifier(
                appCoordinator: appCoordinator,
                showTutorial: $showTutorial,
                showWhatsNew: $showWhatsNew,
                showPlaylistManagement: $showPlaylistManagement,
                showSettings: $showSettings,
                appLanguageRaw: appLanguageRaw,
                accentColor: accentColor
            ))
    }

    /// 当前强调色。唯一取数入口 = `IOSAppearance`（8 色名单），唯一字段 = `accentColorName`
    /// （2026-09-17 设置字段层收口：不再有 `backgroundColorChoice`）。
    /// T11：跟随封面开启且取色成功 → 封面色优先（失败 / 关闭时回落到手动主题色）。
    /// 手动优先的判定只在注入点这一处（与 macOS `AccentStore.color` 同构）。
    private var accentColor: Color {
        if let artworkAccent = artworkAccentCenter.accentColor { return artworkAccent }
        return IOSAppearance.accentColor(forKey: settings.accentColorName)
    }

    private var mainContent: some View {
        LibraryView(
            tracks: tracks,
            showTutorial: $showTutorial,
            showPlaylistManagement: $showPlaylistManagement,
            showSettings: $showSettings,
            onRefresh: performRefresh,
            onManualSync: performManualSync
        )
        .safeAreaInset(edge: .bottom) {
            MiniPlayerView()
                .background(.clear)
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryNeedsRefresh)) { _ in
            Task {
                await refreshLibrary()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            let updated = DeleteSettings.load()
            let visibilityChanged = updated.includeServerTracksInLibrary != settings.includeServerTracksInLibrary
            settings = updated
            AppearanceResolver.apply(forceDark: settings.forceDarkMode)
            // 「服务器曲目入主曲库」切换 → 主曲库立即刷新（其余设置变化不触发全库刷新）
            if visibilityChanged {
                Task { await refreshLibrary() }
            }
        }
        // 语言热切换：重建主内容视图树，并让日期/数字格式一起切。
        // 放在 SheetModifier 之下的 mainContent 上——挂在窗口根会连正在显示的设置 sheet 一起销毁。
        .id(appLanguageRaw.isEmpty ? "system" : appLanguageRaw)
        .environment(\.locale, AppLanguage.locale(forStoredCode: appLanguageRaw))
    }

    @Sendable private func refreshLibrary() async {
        do {
            let allTracks = try await Task.detached(priority: .userInitiated) {
                // 视图层只读查询的唯一入口（LibraryReads），不直连 DatabaseManager；
                // 主曲库可见性过滤（服务器曲目开关 + 非音乐）在入口内统一完成。
                try LibraryReads.mainLibraryTracks()
            }.value

            // CarPlay 连接时剔除不兼容格式：判据与名单的唯一实现在 CarPlayTrackFilter
            if CarPlayTrackFilter.isActive {
                tracks = CarPlayTrackFilter.filtered(allTracks)
                AppLog.info(.ui, "🚗 CarPlay: Filtered \(allTracks.count - tracks.count) incompatible tracks")
            } else {
                tracks = allTracks
            }
        } catch {
            AppLog.error(.ui, "Failed to refresh library: \(error)")
            reportRefreshFailure()
        }
    }

    /// 曲库刷新失败的用户提示（批 5 / E05）。
    /// 选顶部 toast 而不是页内失败条：本函数是全局刷新（通知 / 手动同步都会走），
    /// 没有固定的「页内」落点；重试路径 = 曲库页已有的下拉刷新。
    @MainActor
    private func reportRefreshFailure() {
        actionFeedback.didFail("feedback_library_refresh_failed".localized)
    }

    @Sendable private func performManualSync() async -> (before: Int, after: Int) {
        let trackCountBefore = tracks.count
        await appCoordinator.manualSync()

        // 等索引跑完（IndexingGate = 唯一实现，无忙等；超时兜底不阻塞用户）
        if await IndexingGate.waitUntilIdle(libraryIndexer) == .timedOut {
            AppLog.warn(.ui, "⏱️ ContentView: indexing wait timed out — refreshing anyway")
        }

        await refreshLibrary()
        let trackCountAfter = tracks.count
        return (before: trackCountBefore, after: trackCountAfter)
    }

    @Sendable private func performRefresh() async -> (before: Int, after: Int) {
        let trackCountBefore = tracks.count

        // 等索引跑完（IndexingGate = 唯一实现，无忙等；超时兜底不阻塞用户）
        if await IndexingGate.waitUntilIdle(libraryIndexer) == .timedOut {
            AppLog.warn(.ui, "⏱️ ContentView: indexing wait timed out — refreshing anyway")
        }

        await refreshLibrary()
        let trackCountAfter = tracks.count
        return (before: trackCountBefore, after: trackCountAfter)
    }

}

struct LifecycleModifier: ViewModifier {
    let appCoordinator: AppCoordinator
    let libraryIndexer: LibraryIndexer
    @Binding var refreshTimer: Timer?
    @Binding var showTutorial: Bool
    @Binding var showWhatsNew: Bool
    let onRefresh: @Sendable () async -> Void
    @Environment(AppServices.self) private var services
    @State private var hasPendingIndexRefresh = false

    /// 启动流程 sheet 决策：Tutorial 优先（首次引导）；Tutorial 不需要时检查
    /// 新功能弹窗（内部已排除首次启动）。两 sheet 不会同时置 true。
    private func checkStartupSheets() {
        if TutorialViewModel.shouldShowTutorial() {
            showTutorial = true
        } else if services.whatsNew.shouldShowCurrent() {
            showWhatsNew = true
            services.whatsNew.markSeen(WhatsNewContent.currentVersion)
        }
    }

    func body(content: Content) -> some View {
        content
            .task {
                if appCoordinator.isInitialized {
                    await onRefresh()
                    checkStartupSheets()
                }
            }
            .onChange(of: appCoordinator.isInitialized) { _, isInitialized in
                if isInitialized {
                    Task {
                        await onRefresh()
                        checkStartupSheets()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .trackFound)) { _ in
                if libraryIndexer.isIndexing {
                    hasPendingIndexRefresh = true
                } else {
                    Task { await onRefresh() }
                }
            }
            .onChange(of: libraryIndexer.isIndexing) { _, isIndexing in
                if isIndexing {
                    refreshTimer?.invalidate()
                    refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
                        Task { @MainActor in
                            guard hasPendingIndexRefresh else { return }
                            hasPendingIndexRefresh = false
                            await onRefresh()
                        }
                    }
                } else {
                    refreshTimer?.invalidate()
                    refreshTimer = nil
                    hasPendingIndexRefresh = false
                    Task { await onRefresh() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                // Save player state when app goes to background
                appCoordinator.playerEngine.savePlayerState()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                // Save player state when app is terminated
                appCoordinator.playerEngine.savePlayerState()
            }
    }
}

struct SheetModifier: ViewModifier {
    let appCoordinator: AppCoordinator
    @Binding var showTutorial: Bool
    @Binding var showWhatsNew: Bool
    @Binding var showPlaylistManagement: Bool
    @Binding var showSettings: Bool
    /// 语言选择（由 ContentView 的 @AppStorage 传入：变化即重算本 modifier）
    let appLanguageRaw: String
    /// 当前强调色（由 ContentView 解析后传入：本 modifier 在 .environment(\.appAccentColor) 外层，
    /// 读不到内层注入的环境值 —— 传值而不是再算一遍，保证 sheet 与主界面同色）。
    let accentColor: Color
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showTutorial) {
                TutorialView(onComplete: {
                    showTutorial = false
                    // 全新安装用户引导完成 = 已看过本版通告：记已读，避免 Tutorial 后
                    // 再弹 WhatsNew（下次升级才弹）
                    services.whatsNew.markSeen(WhatsNewContent.currentVersion)
                })
                .accentColor(accentColor)
            }
            .sheet(isPresented: $showWhatsNew) {
                WhatsNewView(onClose: {
                    showWhatsNew = false
                })
                .accentColor(accentColor)
            }
            .sheet(isPresented: $showPlaylistManagement) {
                PlaylistManagementView()
                    .accentColor(accentColor)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    // 语言切换后设置页正文同步换语言（sheet 本身保持展开，不连带销毁）
                    .id(appLanguageRaw.isEmpty ? "system" : appLanguageRaw)
                    .environment(\.locale, AppLanguage.locale(forStoredCode: appLanguageRaw))
                    .accentColor(accentColor)
                    // 真透明弹层：系统 sheet 底色/材质让路，页面里的封面玻璃才是唯一底
                    // （玻璃未生效时 Form 的 .automatic 分组底自己铺满，外观与接入前一致）
                    .presentationBackground(.clear)
            }
            // 歌词时间轴对齐进度 / 结果 sheet：全局唯一宿主（菜单入口在任意列表行都能弹）
            .lyricAlignmentSheet(controller: LyricAlignmentActions.controller)

    }
}

#Preview {
    ContentView()
        .environment(AppCoordinator.shared)
}
