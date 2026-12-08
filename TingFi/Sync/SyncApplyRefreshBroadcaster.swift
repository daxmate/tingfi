//
//  SyncApplyRefreshBroadcaster.swift
//  TingFi
//
//  局域网同步「远端改动已落到本地库」→ 界面刷新广播的**唯一入口**（审计 P07）。
//
//  修前现状：SyncChangeLogApplier.apply 逐行写库后只返回 applied 计数，调用方
//  SyncChangeLogPeer 只记账、不发任何通知 ⇒ 对端改了收藏 / 歌单 / 歌单曲目，
//  本端列表要等重启或手动操作才刷新。本文件把「同步到达 → 界面刷新」收口成一处。
//
//  为什么必须走这一个入口：
//  - 一次 apply 往往落几十上百行（逐行事务）。若每个写入点各自 post，订阅方会被
//    打几十次重拉，所以这里**按会话去抖**：窗口内的多次 apply 合并成一轮广播。
//  - 三个事件一起发（library / playlists / favorites）：同步到达的实体不可预知
//    （一批里可能同时有收藏行与歌单项），订阅方各取所需；漏发一个 = 某类列表停在旧数据。
//  - 以后新增「同步写入后要刷新」的消费方，只订阅通知，不得到处加 post。
//
//  为什么必须主线程：
//  - apply 跑在会话后台线程（GRDB 同步写），而 NotificationCenter 的订阅方是
//    SwiftUI 视图（@MainActor）。后台 post 会让视图在非主线程改状态。
//  - 因此 `scheduleRefresh()` 声明为 @MainActor（编译期保证只在主线程发）；
//    调用方（applier）负责先 hop 到主线程再调（见 SyncChangeLogApplier.apply）。
//
//  去抖参数 300ms（defaultDebounceInterval）：
//  - 一次 apply 的真实耗时（真机批百行、逐行事务）在亚秒级 → 300ms 足够把「同一批
//    push 的连续 apply / 同一会话内的连发」合并成一轮；
//  - 又短到用户感知为「同步一到，列表就动」。更长的窗口（1s）会把两批独立到达的
//    改动粘在一起，界面出现「慢半拍」的观感；
//  - 测试用注入 scheduler 显式触发，不等真实定时器（见 SyncApplyRefreshTests）。
//

import Foundation

/// 去抖调度（只在本文件与测试间使用）：把「`delay` 秒后执行」抽象出来。
/// - 生产：`MainActorRefreshScheduler`（主 actor 上 Task.sleep）
/// - 测试：手动调度器（只记录待触发动作，由用例显式触发，不依赖真实定时器）
@MainActor
protocol SyncApplyRefreshScheduling {
    /// 排定一个延迟执行的动作；返回可取消句柄（去抖窗口内重复请求时取消上一个）。
    func schedule(
        after delay: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any SyncApplyRefreshScheduled
}

/// 已排定的去抖任务（`cancel()` 幂等；取消后动作不再执行）。
@MainActor
protocol SyncApplyRefreshScheduled {
    func cancel()
}

/// 生产调度：主 actor 上睡 `delay` 秒再执行（取消 = 任务取消，动作不再跑）。
@MainActor
final class MainActorRefreshScheduler: SyncApplyRefreshScheduling {
    func schedule(
        after delay: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any SyncApplyRefreshScheduled {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
        return MainActorRefreshScheduledTask(task: task)
    }
}

/// `Task` 的取消句柄（只在主 actor 上使用，故不加 Sendable 豁免）。
@MainActor
private final class MainActorRefreshScheduledTask: SyncApplyRefreshScheduled {
    private let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}

/// 同步到达后的界面刷新广播（**唯一入口**；形状/行为契约见 SyncApplyRefreshTests）。
@MainActor
final class SyncApplyRefreshBroadcaster {
    /// 生产共享实例（applier 通过主 actor 调 `scheduleRefresh()`）。
    static let shared = SyncApplyRefreshBroadcaster()

    /// 去抖窗口（秒）：理由见文件头。
    static let defaultDebounceInterval: TimeInterval = 0.3

    /// 广播动作（生产 = NotificationCenter.default.post；测试注入记录器）。
    private let post: (Notification.Name) -> Void
    private let scheduler: any SyncApplyRefreshScheduling
    private let debounceInterval: TimeInterval
    /// 当前窗口内已排定的广播（重复请求时取消上一次 = 合并）。
    private var pending: (any SyncApplyRefreshScheduled)?

    /// - Parameters:
    ///   - debounceInterval: 去抖窗口（nil = defaultDebounceInterval 0.3s；测试可缩短）
    ///   - scheduler: 延迟调度（nil = 生产主线程调度；测试注入手动时钟）
    ///   - post: 广播动作（nil = NotificationCenter；测试注入记录器）
    ///
    /// ⚠️ 默认值不能写成 `= SyncApplyRefreshBroadcaster.defaultDebounceInterval`：
    /// 默认参数表达式是非隔离上下文，引用 @MainActor 静态属性在 Swift 6 是错误
    /// （harness 编译已实证该警告）。故取 nil、在 isolated init 体内解析。
    init(
        debounceInterval: TimeInterval? = nil,
        scheduler: (any SyncApplyRefreshScheduling)? = nil,
        post: ((Notification.Name) -> Void)? = nil
    ) {
        self.debounceInterval = debounceInterval ?? Self.defaultDebounceInterval
        self.scheduler = scheduler ?? MainActorRefreshScheduler()
        self.post = post ?? { NotificationCenter.default.post(name: $0, object: nil) }
    }

    /// 申请一次刷新：窗口内的多次调用合并成**一轮**广播（三个事件各一次）。
    /// 必须在主线程调用（@MainActor 编译期保证）。
    func scheduleRefresh() {
        pending?.cancel()
        pending = scheduler.schedule(after: debounceInterval) { [weak self] in
            self?.pending = nil
            self?.broadcastNow()
        }
    }

    /// 三个事件一起发的理由见文件头（订阅方各取所需，漏发 = 某类列表不刷新）。
    private func broadcastNow() {
        post(.libraryNeedsRefresh)
        post(.playlistsChanged)
        post(.favoritesChanged)
    }
}
