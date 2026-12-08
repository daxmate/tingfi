//
//  TimeABLoop.swift
//  TingFi
//
//  B19 AB 循环全局化：播放器层面的「任意时间点 A/B 秒点」循环，不依赖跟唱、
//  不依赖歌词。区间语义 [A, B)，到 B 点回 A 点。
//
//  与跟唱内 AB 循环的分工（2026-12-09 任务口径）：
//    - 跟唱模式内的 AB 循环仍是**歌词行号**语义（KaraokeController.ABLoopState），行为不变；
//    - 普通播放用本文件的**时间**语义；
//    - 两套状态各自独立保存，互不清空；同时开启时跟唱行号循环优先（tick 不抢 seek），
//      退出跟唱后时间循环按原区间继续。
//
//  本文件只放纯逻辑（区间判定 + 状态机），实际 seek / 播放器接线在
//  PlayerEngine+TimeABLoop.swift —— 纯逻辑可在无音频设备的单测里全覆盖。
//
import Foundation

// MARK: - 区间

/// 时间 AB 区间。构造即校验：非有限值 / 负起点 / 终点不大于起点 → nil。
struct TimeABLoop: Equatable, Sendable {
    let start: TimeInterval
    let end: TimeInterval

    init?(start: TimeInterval, end: TimeInterval) {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        self.start = start
        self.end = end
    }

    var duration: TimeInterval { end - start }

    /// 区间语义 [start, end)：B 点本身已出区间。
    func contains(_ time: TimeInterval) -> Bool {
        time >= start && time < end
    }

    /// 到 B 点（含越过）即应回跳。
    func shouldLoop(at time: TimeInterval) -> Bool {
        time >= end
    }
}

// MARK: - 状态机

/// 时间 AB 循环状态机（纯逻辑）。播放器只负责把 seekTargetIfNeeded 返回的
/// 目标交给既有 seek 链路，并把结果回报给 completeJump。
struct TimeABLoopCoordinator: Equatable, Sendable {
    private(set) var loop: TimeABLoop?
    private(set) var isEnabled = true
    /// 设置循环时的曲目；切歌后旧区间不再生效（不自动清除，避免误丢用户设置）。
    private(set) var boundTrackId: String?
    /// 连续 seek 失败计数：达到上限自动停用，避免每 tick 重复 seek 卡死播放。
    private(set) var consecutiveFailures = 0
    /// seek 在途：异步 seek 期间 tick 仍会读到旧时间，必须压住重复触发。
    private(set) var isJumpInFlight = false

    static let maxConsecutiveFailures = 3

    /// 设置/替换区间。非法参数返回 false 且不改动现状。
    @discardableResult
    mutating func setLoop(start: TimeInterval, end: TimeInterval, trackId: String?) -> Bool {
        guard let newLoop = TimeABLoop(start: start, end: end) else { return false }
        loop = newLoop
        boundTrackId = trackId
        consecutiveFailures = 0
        isJumpInFlight = false
        return true
    }

    mutating func clear() {
        loop = nil
        boundTrackId = nil
        consecutiveFailures = 0
        isJumpInFlight = false
    }

    mutating func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        isJumpInFlight = false
    }

    /// 到 B 点返回应 seek 的 A 点；其余情况 nil。
    ///
    /// - Parameters:
    ///   - time: 当前播放位置（秒）
    ///   - currentTrackId: 当前曲目 stableId（与设置时不一致 = 已切歌）
    ///   - karaokeLineLoopActive: 跟唱行号 AB 循环是否生效（生效时让位，不抢 seek）
    mutating func seekTargetIfNeeded(
        at time: TimeInterval,
        currentTrackId: String?,
        karaokeLineLoopActive: Bool
    ) -> TimeInterval? {
        guard isEnabled, let loop, !isJumpInFlight else { return nil }
        guard boundTrackId == nil || boundTrackId == currentTrackId else { return nil }
        guard !karaokeLineLoopActive else { return nil }
        guard loop.shouldLoop(at: time) else { return nil }
        isJumpInFlight = true
        return loop.start
    }

    /// seek 结算：回到区间内 = 成功（清失败计数）；仍在 B 点之后 = 失败累计，
    /// 连续失败达到上限自动停用（区间保留，用户可重新打开开关）。
    mutating func completeJump(at time: TimeInterval) {
        guard isJumpInFlight else { return }
        isJumpInFlight = false
        guard let loop, time >= loop.end else {
            consecutiveFailures = 0
            return
        }
        consecutiveFailures += 1
        if consecutiveFailures >= Self.maxConsecutiveFailures {
            isEnabled = false
        }
    }
}

// MARK: - 与跟唱行号循环的共存口径

enum TimeABLoopCoexistence {
    /// 跟唱行号 AB 生效时，时间 AB 让位（不 seek、不清状态）。
    static func karaokeLineLoopActive(
        isKaraokeOn: Bool,
        hasKaraokeABLoop: Bool
    ) -> Bool {
        isKaraokeOn && hasKaraokeABLoop
    }
}
