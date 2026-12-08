//
//  FavoritesStore.swift
//  TingFi
//
//  收藏状态的**唯一事实源**（iOS；2026-12-08 UI 刷新批 2）。
//
//  为什么需要：收藏状态此前在 6 个视图里各存一份 `@State isFavorite`，只在 onAppear /
//  切歌时读一次库 —— 写入口（AppCoordinator.toggleFavorite → .favoritesChanged）通知发得
//  没错，但展示端没有共享订阅者，于是「在喜欢列表里取消红心，行不消失」「播放页开着时
//  用 Siri 改收藏，红心不动」。同一语义多处手工维护 = 必然不一致（项目「共享语义唯一入口」
//  纪律）。本 store 把这 6 份本地状态收口成一份只读快照。
//
//  语义（三条不变量）：
//   1. **只读**：本 store 不写 DB、不调 AppCoordinator。收藏写入的唯一入口仍是
//      `AppCoordinator.toggleFavorite / setFavorite / setFavorites`（它们负责发 .favoritesChanged）。
//   2. **订阅即刷新**：收到 .favoritesChanged 就重读一次全量 id 快照。批 1 已保证写入口
//      同步 post，故「点红心 → store 更新 → 所有消费视图重绘」在同一次事件里完成。
//   3. **视图不许自持 isFavorite**：视图只读 `isFavorite(trackStableId:)`；本地 @State 副本
//      会让不同视图对同一首歌给出不同答案（CI 由 FavoritesStoreTests 静态契约守）。
//      唯一例外：被 `.equatable()` 包裹的 TrackRowView 由宿主传入 `isFavorite` 快照，
//      且快照必须参与其 `==` 比较（否则 EquatableView 会短路收藏刷新）。
//
//  生命周期：跟随单例（App 进程级），observer 无需销毁。视图侧由组合根
//  `TingFiApp` 的 `.environment(FavoritesStore.shared)` 注入（勿在视图里读 .shared）。
//
// target: ios-only（消费端 PlayerView / 各类曲目行均为 iOS 视图；Mac 行走 MacTrackMenuModel.favoriteIds）
//
import Combine
import Foundation
import Observation

@MainActor
@Observable
final class FavoritesStore {
    static let shared = FavoritesStore()

    /// 当前收藏曲目的 stableId 快照（视图按属性追踪自动重绘）
    private(set) var favoriteIds: Set<String> = []

    /// 读库入口（测试注入 seam；生产 = LibraryReads.favoriteIds）
    private let reader: () throws -> Set<String>

    private var cancellables = Set<AnyCancellable>()

    /// 生产单例：默认读库入口 + 启动即取一次快照
    /// （否则 App 冷启动后所有红心都是空心，直到第一次收藏变更）。
    private init() {
        reader = { try LibraryReads.favoriteIds() }
        refresh()
        observeFavoriteChanges()
    }

    /// 测试入口：注入 reader（内部契约测试用，业务侧一律用 shared）
    internal init(reader: @escaping () throws -> Set<String>) {
        self.reader = reader
        refresh()
        observeFavoriteChanges()
    }

    func isFavorite(_ trackStableId: String) -> Bool {
        favoriteIds.contains(trackStableId)
    }

    /// 重读全量收藏快照。失败只记日志并**保留旧值**——收藏展示不该因一次读库失败清空。
    func refresh() {
        do {
            favoriteIds = try reader()
        } catch {
            AppLog.error(.ui, "Failed to refresh favorites: \(error)")
        }
    }

    // MARK: - 订阅

    /// 写入口（AppCoordinator）已同步 post；这里只负责把事件翻成一次重读。
    private func observeFavoriteChanges() {
        NotificationCenter.default
            .publisher(for: .favoritesChanged)
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            .store(in: &cancellables)
    }
}
