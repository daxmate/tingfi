//
//  RadioController.swift
//  TingFi
//
//  T13 种子电台：会话控制器（MainActor，依赖注入）。
//
//  职责边界：
//    · 只做「开始 / 结束 / 模式 / 续批」的编排；出队规则在 RadioSession（纯逻辑）。
//    · 播放器通过 RadioPlaybackDriving 注入 —— 生产实现见 RadioPlayerEngineDriver.swift，
//      单测用替身，不依赖 PlayerEngine 单例。
//    · 曲库快照通过 RadioLibraryLoading 注入 —— 生产实现复用
//      RecommendationDataSource.loadInput（本地画像唯一 I/O 点）。
//    · 会话状态 Codable 落盘（种子 / 已发放 / 艺人记录 / 模式 / 游标）；
//      损坏 → 删除文件、干净退出，绝不崩。
//    · 进入电台前的队列快照只保留一层（内存），不持久化。
//

import Foundation
import Observation
import os

// MARK: - 播放侧注入缝

/// 播放队列快照（结束电台时恢复用；仅内存，不落盘）。
struct RadioQueueSnapshot: Equatable, Sendable {
    var queueStableIds: [String]
    var currentIndex: Int
}

/// 播放侧最小接口（生产 = PlayerEngine 适配器；单测 = 替身）。
@MainActor
protocol RadioPlaybackDriving: AnyObject {
    /// 当前播放队列（stableId 顺序）。
    var currentQueueStableIds: [String] { get }
    /// 当前播放曲目。
    var currentTrackStableId: String? { get }
    /// 当前曲目之后还有多少首未播。
    var remainingTrackCount: Int { get }

    func snapshot() -> RadioQueueSnapshot?
    /// 用给定队列从种子曲开始播放（替换当前队列）。返回 false = 种子曲已不在曲库。
    func startRadio(seedStableId: String, queueStableIds: [String]) async -> Bool
    /// 把曲目追加到队列尾部；返回真正追加的条数（曲目被删时可能少于入参）。
    func appendToQueue(_ stableIds: [String]) -> Int
    /// 恢复快照队列。不自动跳曲：保持当前正在播的曲目，把它并回队列。
    func restore(_ snapshot: RadioQueueSnapshot)
    /// 订阅 / 取消订阅曲目切换（nil = 取消）。
    func observeTrackChanges(_ handler: (@MainActor () -> Void)?)
}

/// 曲库快照来源（生产复用现有推荐画像读取；单测注入固定快照）。
protocol RadioLibraryLoading: Sendable {
    func load() async -> RadioLibrarySnapshot?
}

// MARK: - 结束电台的队列恢复计划（纯函数）

/// 恢复快照队列时的「当前曲目并回」口径。
///
/// 用户口径（任务包）：结束电台不自动跳曲，当前播到哪算哪。
/// 因此快照里没有当前曲（它来自电台队列）时，把它插到快照当前项之后，
/// 而不是切回快照里的旧曲目。
enum RadioRestorePlan {
    struct Plan: Equatable, Sendable {
        var queueStableIds: [String]
        var currentIndex: Int
    }

    static func make(snapshot: RadioQueueSnapshot, currentTrackStableId: String?) -> Plan {
        var ids = snapshot.queueStableIds
        guard !ids.isEmpty else {
            return Plan(queueStableIds: currentTrackStableId.map { [$0] } ?? [], currentIndex: 0)
        }
        if let current = currentTrackStableId, !ids.contains(current) {
            let insert = min(max(0, snapshot.currentIndex + 1), ids.count)
            ids.insert(current, at: insert)
            return Plan(queueStableIds: ids, currentIndex: insert)
        }
        if let current = currentTrackStableId, let index = ids.firstIndex(of: current) {
            return Plan(queueStableIds: ids, currentIndex: index)
        }
        return Plan(
            queueStableIds: ids,
            currentIndex: min(max(0, snapshot.currentIndex), ids.count - 1)
        )
    }
}

// MARK: - 持久化

/// 电台会话 JSON 存储（落点由组合根注入；损坏 = 删除并返回 nil）。
struct RadioSessionStore {
    let url: URL?

    func load() -> RadioSession? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        guard let session = try? JSONDecoder().decode(RadioSession.self, from: data) else {
            // 状态损坏：删除脏文件，干净退出电台（下次启动不再尝试恢复）。
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard session.version == RadioSession.schemaVersion else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return session
    }

    func save(_ session: RadioSession?) {
        guard let url else { return }
        do {
            if let session {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(session).write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        } catch {
            // 持久化失败不影响本次电台；下次启动只是不能续。
            Self.logger.warning("radio session save failed: \(String(describing: error))")
        }
    }

    private static let logger = Logger(subsystem: "com.tingfi.app", category: "radio")
}

// MARK: - 控制器

@MainActor
@Observable
final class RadioController {
    /// 当前会话（nil = 未在电台中）。
    private(set) var session: RadioSession?
    /// 开始 / 换模式 / 续批进行中（UI 用来禁用重复入口）。
    private(set) var isWorking = false

    var isActive: Bool { session != nil }
    var mode: RadioMode? { session?.mode }
    var seedTrackStableId: String? { session?.seed.trackStableId }
    var isExhausted: Bool { session?.isExhausted ?? false }

    @ObservationIgnored private let driver: any RadioPlaybackDriving
    @ObservationIgnored private let librarySource: any RadioLibraryLoading
    @ObservationIgnored private let store: RadioSessionStore
    @ObservationIgnored private let randomSeedProvider: () -> UInt64
    /// 进入电台前的队列快照（仅内存一层；App 重启后不可恢复原队列）。
    @ObservationIgnored private var preRadioSnapshot: RadioQueueSnapshot?
    @ObservationIgnored private var isRefilling = false

    private static let logger = Logger(subsystem: "com.tingfi.app", category: "radio")

    init(
        driver: any RadioPlaybackDriving,
        librarySource: any RadioLibraryLoading,
        store: RadioSessionStore,
        randomSeedProvider: @escaping () -> UInt64
    ) {
        self.driver = driver
        self.librarySource = librarySource
        self.store = store
        self.randomSeedProvider = randomSeedProvider
        session = store.load()
        if session != nil {
            driver.observeTrackChanges { [weak self] in
                self?.handleTrackChanged()
            }
        }
    }

    // MARK: 开始 / 结束

    /// 以指定曲目开始电台：立即播放种子曲，并用「种子 + 首批」替换当前播放队列。
    /// 进入前的队列快照保留在内存（一层），结束电台时恢复。
    @discardableResult
    func startRadio(trackStableId: String) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }

        guard let library = await librarySource.load() else {
            Self.logger.warning("radio start aborted: library snapshot unavailable")
            return false
        }
        guard var next = RadioSession.make(
            seedStableId: trackStableId,
            library: library,
            randomSeed: randomSeedProvider()
        ) else {
            Self.logger.warning("radio start aborted: seed track missing")
            return false
        }

        // 规则 3：排除当前播放队列里已有的曲目（种子曲除外，它就是即将播放的那首）。
        var queued = Set(driver.currentQueueStableIds)
        queued.remove(trackStableId)
        let picks = next.takeBatch(
            size: RadioSessionPolicy.initialBatchSize - 1,
            excludingQueued: queued
        )
        let queue = [trackStableId] + picks

        // 已在电台中再次点「以这首歌开始电台」：保留最初进入电台前的队列快照（只一层）。
        let previous = session == nil ? driver.snapshot() : preRadioSnapshot
        guard await driver.startRadio(seedStableId: trackStableId, queueStableIds: queue) else {
            Self.logger.warning("radio start aborted: player refused seed")
            return false
        }

        preRadioSnapshot = previous
        session = next
        store.save(next)
        driver.observeTrackChanges { [weak self] in
            self?.handleTrackChanged()
        }
        Self.logger.info("radio started: seed=\(trackStableId) queue=\(queue.count)")
        return true
    }

    /// 结束电台：默认恢复进入前的队列快照（不自动跳曲）。
    /// restoreQueue=false = 队列已被用户换成别的内容（例如点播了别的歌），只清会话。
    func endRadio(restoreQueue: Bool = true) {
        driver.observeTrackChanges(nil)
        if restoreQueue, let snapshot = preRadioSnapshot {
            driver.restore(snapshot)
        }
        preRadioSnapshot = nil
        session = nil
        store.save(nil)
        Self.logger.info("radio ended (restoreQueue=\(restoreQueue))")
    }

    // MARK: 模式

    /// 模式微调：只重排未发放候选，已进入播放队列的曲目不动。
    @discardableResult
    func setMode(_ mode: RadioMode) async -> Bool {
        guard var next = session, next.mode != mode, !isRefilling else { return false }
        guard let library = await librarySource.load() else { return false }
        next.applyMode(mode, library: library)
        session = next
        store.save(next)
        return true
    }

    // MARK: 自动续批

    /// 曲目切换后的唯一触发点。
    ///
    /// 1. 队列里已经没有任何本会话发放的曲目 → 用户换了队列 → 静默退出电台（不恢复快照）。
    /// 2. 剩余未播 < 阈值 → 异步续批（同一时间只允许一个续批任务）。
    func handleTrackChanged() {
        guard let session else { return }
        let queue = driver.currentQueueStableIds
        let issued = session.issuedSet
        guard queue.contains(where: issued.contains) else {
            endRadio(restoreQueue: false)
            return
        }
        guard driver.remainingTrackCount < RadioSessionPolicy.refillThreshold else { return }
        Task { await refillNow() }
    }

    /// 续批（生产由 handleTrackChanged 触发；测试可直接 await）。
    ///
    /// 失败（曲库读不到 / 无候选）只结束本次续批，不进入重试循环：
    /// 下一次曲目切换才会再次评估。
    @discardableResult
    func refillNow() async -> Int {
        guard !isRefilling, var next = session else { return 0 }
        isRefilling = true
        defer { isRefilling = false }

        guard let library = await librarySource.load() else {
            Self.logger.warning("radio refill aborted: library snapshot unavailable")
            return 0
        }
        next.replenishIfNeeded(library: library)
        let picks = next.takeBatch(
            size: RadioSessionPolicy.refillBatchSize,
            excludingQueued: Set(driver.currentQueueStableIds)
        )

        session = next
        store.save(next)
        guard !picks.isEmpty else {
            Self.logger.info("radio exhausted: no candidates left")
            return 0
        }
        let appended = driver.appendToQueue(picks)
        Self.logger.info("radio refilled: picked=\(picks.count) appended=\(appended)")
        return appended
    }
}
