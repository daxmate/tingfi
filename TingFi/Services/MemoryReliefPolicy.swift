//
//  MemoryReliefPolicy.swift
//  TingFi
//
//  「什么时候做一次性内存归还」的纯策略（2026-12-07，两端共享）。
//
//  背景：停止播放 / 主窗不可见后，封面内存缓存与 malloc 空闲页仍然占着 footprint。
//  归还动作本身（清缓存 + `malloc_zone_pressure_relief`）在 Mac 薄壳里
//  （`TingFi/Mac/MacMemoryRelief.swift`）；这里只放**可单测的判定**，
//  避免把「什么时候该归还」写死在通知回调里。
//
//  纪律：
//  - 暂停不是停止（`.playing → .paused` 不归还：用户随时会继续播）
//  - 前一态未知（App 刚起 / 视图刚重建）或重复 `.stopped` 不归还（幂等）
//

import Foundation

enum MemoryReliefPolicy {
    /// 播放态（与 `PlayerEngine.PlaybackState` 一一对应；映射点只在 Mac 薄壳里）。
    enum PlaybackPhase: Equatable {
        case stopped
        case playing
        case paused
        case loading
    }

    /// 只有「从非 stopped 进入 stopped」才归还。
    static func shouldRelieve(previous: PlaybackPhase?, current: PlaybackPhase) -> Bool {
        guard current == .stopped else { return false }
        guard let previous else { return false }
        return previous != .stopped
    }
}
