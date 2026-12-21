//
//  TrackScopedResultGate.swift
//  TingFi
//
//  「按当前曲目作用域发起异步取数」的结果写回守卫（纯逻辑，无 SwiftUI/AppKit 依赖）。
//
//  为什么需要唯一入口：macOS 播放页右栏 / 整窗玻璃 / 迷你窗 / sheet / 设置窗都会在切歌后
//  `await getArtwork(for:)` 等异步取数。SwiftUI 取消旧 `.task(id:)` 并不会中断已经挂起在
//  `await` 里的取数；旧任务恢复后若无守卫，会把旧曲目的结果（封面 / nil / 歌词 / 跟唱行）
//  覆盖到新曲目上（2026-12-21 用户反馈：切歌后右栏大封面不跟随）。旧任务必须丢弃，当前曲目
//  自己的结果（含 nil = 无封面要清掉旧图）必须照常写回。
//
//  target: mac-only（TingFiMac target）
//

import Foundation

/// 曲目作用域异步结果的当前性守卫（`Sendable` 值，可跨 `await` 传递）。
///
/// 用法：
/// ```swift
/// let gate = TrackScopedResultGate(trackId: track.stableId)
/// let image = await services.artworkManager.getArtwork(for: track)
/// guard gate.accepts(currentTrackId: displayTrack?.stableId) else { return }
/// artwork = image
/// artworkTrackId = gate.trackId
/// ```
///
/// `currentTrackId == nil`（当前无展示曲目）时任何在途结果都不算当前 → 不接受。
struct TrackScopedResultGate: Equatable, Sendable {
    /// 发起异步取数时的曲目标识；写回键只从这里读，避免调用方写错曲目。
    let trackId: String

    /// `await` 恢复后判定：当前曲目仍是发起时那首才允许写回；结果 nil / 空值同样按此判定。
    func accepts(currentTrackId: String?) -> Bool {
        guard let currentTrackId else { return false }
        return currentTrackId == trackId
    }
}
