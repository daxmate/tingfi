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

    /// 只有「从非 stopped 进入 stopped」才**登记**归还。
    static func shouldRelieve(previous: PlaybackPhase?, current: PlaybackPhase) -> Bool {
        guard current == .stopped else { return false }
        guard let previous else { return false }
        return previous != .stopped
    }

    /// 进入 stopped 后**延迟**多久才真正归还（秒）。
    ///
    /// 背景（2026-12-09 真机）：macOS 切歌是
    /// `.playing → .loading → .stopped → .playing`，每切一首都会经过一次 stopped。
    /// 原来「进 stopped 立刻归还」= 每切一首清空一次封面内存缓存，正在显示的封面在
    /// 「清空 → 重新取图」之间会空白，用户反复切几次才回来（日志每切一首都有
    /// `🗑️ ArtworkManager memory cache cleared` + `🧠 内存归还 trigger=playback-stopped`）。
    /// 延迟窗口内离开 stopped（继续播放 / 正在切歌）就取消，只有**真的停下**才归还。
    static let stoppedReliefDelaySeconds: TimeInterval = 15

    /// 延迟窗口到期时是否真的归还：仍停在 stopped 才归还（离开 stopped = 已取消）。
    static func shouldPerformDelayedRelief(current: PlaybackPhase) -> Bool {
        current == .stopped
    }
}
