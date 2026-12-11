//
//  RadioPlayerEngineDriver.swift
//  TingFi
//
//  T13 种子电台：PlayerEngine 适配器 + 组合根入口。
//
//  本文件是电台与播放器之间唯一的桥：
//    · 开始电台 = PlayerEngine.playTrack(seed, queue:)（替换队列并立即播放）；
//    · 续批 = PlayerEngine.addToQueue（只追加，不打断当前曲）；
//    · 结束电台 = PlayerEngine.replaceQueuePreservingCurrent（不跳曲 / 不 seek）。
//
//  TingFi target only（引用 PlayerEngine / LibraryReads / LibraryRoot）。
//

import Combine
import Foundation

@MainActor
final class PlayerEngineRadioDriver: RadioPlaybackDriving {
    private let player: PlayerEngine
    private var trackChangeCancellable: AnyCancellable?

    init(player: PlayerEngine = .shared) {
        self.player = player
    }

    var currentQueueStableIds: [String] {
        player.playbackQueue.map(\.stableId)
    }

    var currentTrackStableId: String? {
        player.currentTrack?.stableId
    }

    var remainingTrackCount: Int {
        max(0, player.playbackQueue.count - player.currentIndex - 1)
    }

    func snapshot() -> RadioQueueSnapshot? {
        guard !player.playbackQueue.isEmpty else { return nil }
        return RadioQueueSnapshot(
            queueStableIds: player.playbackQueue.map(\.stableId),
            currentIndex: player.currentIndex
        )
    }

    func startRadio(seedStableId: String, queueStableIds: [String]) async -> Bool {
        guard let tracks = try? LibraryReads.tracksPreservingOrder(stableIds: queueStableIds),
              let seed = tracks.first(where: { $0.stableId == seedStableId })
        else { return false }
        await player.playTrack(seed, queue: tracks)
        return true
    }

    func appendToQueue(_ stableIds: [String]) -> Int {
        guard !stableIds.isEmpty,
              let tracks = try? LibraryReads.tracksPreservingOrder(stableIds: stableIds)
        else { return 0 }
        let existing = Set(player.playbackQueue.map(\.stableId))
        var appended = 0
        for track in tracks where !existing.contains(track.stableId) {
            player.addToQueue(track)
            appended += 1
        }
        return appended
    }

    func restore(_ snapshot: RadioQueueSnapshot) {
        let plan = RadioRestorePlan.make(
            snapshot: snapshot,
            currentTrackStableId: player.currentTrack?.stableId
        )
        let fetched = (try? LibraryReads.tracksPreservingOrder(stableIds: plan.queueStableIds)) ?? []
        var byId: [String: Track] = [:]
        for track in fetched {
            byId[track.stableId] = track
        }
        var tracks = plan.queueStableIds.compactMap { byId[$0] }
        if let current = player.currentTrack, byId[current.stableId] == nil {
            let insert = min(max(0, plan.currentIndex), tracks.count)
            tracks.insert(current, at: insert)
        }
        guard !tracks.isEmpty else { return }
        let index = player.currentTrack.flatMap { current in
            tracks.firstIndex { $0.stableId == current.stableId }
        } ?? min(max(0, plan.currentIndex), tracks.count - 1)
        player.replaceQueuePreservingCurrent(tracks, preferredIndex: index)
    }

    func observeTrackChanges(_ handler: (@MainActor () -> Void)?) {
        trackChangeCancellable = nil
        guard let handler else { return }
        trackChangeCancellable = player.currentTrackPublisher.sink { _ in
            Task { @MainActor in handler() }
        }
    }
}

// MARK: - 组合根

/// 电台的生产装配点（视图层不得直接引用；组合根注入 RadioController.live）。
///
/// 命名成 `RadioController.live` 而不是 `RadioController.live`：组合根装配契约按
/// `.environment(<消费类型>.xxx)` 的字面形态校验，类型名对不上的写法会让契约漏检
/// （视图读到未装配对象 = 运行时致命错）。
extension RadioController {
    @MainActor
    static let live = RadioController(
        driver: PlayerEngineRadioDriver(),
        librarySource: RecommendationRadioLibrarySource(),
        store: RadioSessionStore(
            url: LibraryRoot.scopedURL(
                hidden: ["state", "radio-session.json"],
                macOS: ["radio-session.json"],
                isFile: true
            )
        ),
        randomSeedProvider: { UInt64.random(in: .min ... .max) }
    )
}
