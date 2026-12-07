//
//  MacMemoryRelief.swift
//  TingFi
//  TingFiMac target only.
//
//  一次性内存归还的触发面与执行薄壳（2026-12-07）。
//
//  归还内容：清空封面内存缓存（`ArtworkManager.clearCache()`）+ 让 malloc 归还
//  本进程的空闲页（`malloc_zone_pressure_relief(nil, 0)` = 全部 zone，goal 0）。
//  何时归还由共享纯策略 `MemoryReliefPolicy`（可单测）决定：
//  ① 播放态从非 stopped 进入 stopped（暂停不算停止）
//  ② 主窗从可见变为不可见（最小化 / 被完全遮挡 / orderOut）
//
//  本文件只做两件事：把判定接到 SwiftUI 生命周期上，以及真正执行归还。
//

import Darwin
import SwiftUI

/// 归还触发源（写进日志，便于真机核对是哪条路径还的）。
enum MacMemoryReliefTrigger: String {
    case playbackStopped = "playback-stopped"
    case windowHidden = "window-hidden"
}

@MainActor
enum MacMemoryRelief {
    /// 具名一次性动作：清封面内存缓存 + 归还 malloc 空闲页。幂等，可重复调用。
    /// 只允许从「非播放中」的判定路径调用（见 `MacPlaybackMemoryReliefProbe`）。
    static func relieve(_ trigger: MacMemoryReliefTrigger) {
        ArtworkManager.shared.clearCache()
        let reclaimed = malloc_zone_pressure_relief(nil, 0)
        AppLog.info(.general, "🧠 内存归还 trigger=\(trigger.rawValue) reclaimed=\(reclaimed)B")
    }
}

extension MemoryReliefPolicy.PlaybackPhase {
    /// PlayerEngine 播放态 → 策略输入。唯一映射点：新增 case 时这里编译不过。
    init(_ state: PlayerEngine.PlaybackState) {
        switch state {
        case .stopped: self = .stopped
        case .playing: self = .playing
        case .paused: self = .paused
        case .loading: self = .loading
        }
    }
}

// MARK: - 触发面（挂在主窗根，见 TingFiMacApp 的 WindowGroup）

/// 主窗可见性 → 内存归还。只在「可见 → 不可见」这一次转变上触发。
struct MacMainWindowMemoryReliefProbe: View {
    @State private var gate = MacWindowHiddenReliefGate()

    var body: some View {
        MacWindowVisibilityProbe { gate.visibilityChanged($0) }
            .frame(width: 0, height: 0)
    }
}

/// 可见性边沿检测（非 SwiftUI 状态：探针回调发生在 SwiftUI 更新周期内）。
@MainActor
final class MacWindowHiddenReliefGate {
    private var lastVisibility: Bool?

    nonisolated init() {}

    func visibilityChanged(_ visible: Bool) {
        defer { lastVisibility = visible }
        guard lastVisibility == true, !visible else { return }
        MacMemoryRelief.relieve(.windowHidden)
    }
}

/// 播放态 → 内存归还。`.stopped` 才触发（暂停不触发；播放中绝不触发）。
struct MacPlaybackMemoryReliefProbe: View {
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: player.playbackState) { old, new in
                let previous = MemoryReliefPolicy.PlaybackPhase(old)
                let current = MemoryReliefPolicy.PlaybackPhase(new)
                guard MemoryReliefPolicy.shouldRelieve(previous: previous, current: current) else { return }
                MacMemoryRelief.relieve(.playbackStopped)
            }
    }
}
