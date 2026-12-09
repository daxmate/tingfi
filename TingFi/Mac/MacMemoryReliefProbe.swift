//
//  MacMemoryReliefProbe.swift
//  TingFi
//  TingFiMac target only.
//
//  内存归还的**触发面**（2026-12-07）：把窗口可见性 / 播放态接到归还动作上。
//
//  为什么和 `MacMemoryRelief` 分成两个文件：归还实现要直连 `ArtworkManager.shared`，
//  而 `ViewSharedSingletonContractTests` 的棘轮规定**声明了 SwiftUI View 的文件**不许
//  新增 `<Type>.shared`。本文件只声明 View、只调用 `MacMemoryRelief.relieve`，
//  不碰单例；实现留在 `MacMemoryRelief.swift`（不声明 View 的文件）。
//

import SwiftUI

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

/// 播放态 → 内存归还。**真正停下**才触发（暂停不触发；播放中绝不触发）。
///
/// 2026-12-09 真机：切歌在 macOS 上是 `.playing → .loading → .stopped → .playing`，
/// 每切一首都会经过 stopped —— 立刻归还会清掉正在显示的封面（反复切几次才恢复）。
/// 所以改成「停在 stopped 超过 `stoppedReliefDelaySeconds` 才归还」；
/// 离开 stopped（继续播放 / 正在切歌）由 `.task(id:)` 自动取消等待。
struct MacPlaybackMemoryReliefProbe: View {
    @Environment(PlayerEngine.self) private var player
    /// 进入 stopped 的次数（只作 `.task(id:)` 的触发器：每次进入重开一次等待）。
    @State private var stopTick = 0

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: player.playbackState) { old, new in
                let previous = MemoryReliefPolicy.PlaybackPhase(old)
                let current = MemoryReliefPolicy.PlaybackPhase(new)
                guard MemoryReliefPolicy.shouldRelieve(previous: previous, current: current) else { return }
                stopTick += 1
            }
            .task(id: stopTick) {
                guard stopTick > 0 else { return }
                let delay = UInt64(MemoryReliefPolicy.stoppedReliefDelaySeconds * 1_000_000_000)
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                let current = MemoryReliefPolicy.PlaybackPhase(player.playbackState)
                guard MemoryReliefPolicy.shouldPerformDelayedRelief(current: current) else { return }
                MacMemoryRelief.relieve(.playbackStopped)
            }
    }
}
