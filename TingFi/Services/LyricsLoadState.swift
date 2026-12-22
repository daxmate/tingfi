//
//  LyricsLoadState.swift
//  TingFi
//
//  播放页「歌词加载态」生命周期唯一状态机（macOS 播放页 / iOS 播放页 / CarPlay 播放页共用）。
//
//  为什么需要唯一入口：此前三个消费点各自用 Bool（lyricsLoading / isLoadingLyrics）
//  在 await 前后手写 true/false，任一早退都会把 loading 留在 true ——
//  切歌守卫拒绝（guard gate.accepts ... else { return }）、displayTrack 变 nil 的
//  重置分支、任务取消 / 被新任务顶替，都会让歌词面板一直停在「正在加载歌词」
//  （2026-12-22 用户真机：每次新安装后右栏歌词一直加载，切歌才恢复；
//    app.log 显示 getLyrics 已返回 aligned 歌词，但 UI 仍是 loading）。
//
//  做法：加载态是「代次令牌」的所有权：
//    · begin  发起请求：递增代次并记下令牌（showsLoading 默认 true，进入 loading）；
//    · finish 请求结束（成功 / 无歌词 / 守卫早退 / 取消都走它）：仅当令牌仍是当前请求
//             才清除 loading，并返回「结果是否仍可写回」；
//    · isCurrent 结果写回前核对归属（陈旧结果不写回、也不动新请求的 loading）；
//    · cancelAll 曲目切到「无曲目」/ 放弃加载：作废在途请求并立刻结束 loading。
//  视图层只读 isLoading / loadingTrackId，不再直接写 Bool。
//
//  target: shared（TingFi + TingFiMac 同源；纯 Foundation，无 UI 依赖，可直接编进测试包）
//

import Foundation

/// 一次歌词加载请求的令牌（曲目 + 代次）。同一曲目重复发起也会得到不同代次。
struct LyricsLoadToken: Equatable, Sendable {
    /// 发起请求时的曲目标识
    let trackId: String
    /// 代次号（单调递增）
    let generation: UInt64
}

/// 歌词加载态生命周期状态机（纯值类型，主线程/MainActor 上使用）。
struct LyricsLoadState: Equatable, Sendable {
    private struct InFlight: Equatable, Sendable {
        let token: LyricsLoadToken
        let showsLoading: Bool
    }

    private var current: InFlight?
    private var lastGeneration: UInt64 = 0

    /// 是否应展示「正在加载歌词」。
    var isLoading: Bool {
        current?.showsLoading ?? false
    }

    /// 正在 loading 的曲目标识（静默重取 / 未加载时为 nil）。
    var loadingTrackId: String? {
        guard let inFlight = current, inFlight.showsLoading else { return nil }
        return inFlight.token.trackId
    }

    /// 发起一次歌词加载请求。
    /// - Parameter showsLoading: 已有歌词可显示时的重取（对齐/手动歌词变更）传 false，
    ///   避免把正在显示的歌词遮成加载卡片；无歌词可显示时传 true。
    @discardableResult
    mutating func begin(trackId: String, showsLoading: Bool = true) -> LyricsLoadToken {
        lastGeneration &+= 1
        let token = LyricsLoadToken(trackId: trackId, generation: lastGeneration)
        current = InFlight(token: token, showsLoading: showsLoading)
        return token
    }

    /// 该令牌是否仍是当前在途请求（结果是否还允许写回）。
    func isCurrent(_ token: LyricsLoadToken) -> Bool {
        current?.token == token
    }

    /// 结束一次请求：仅当令牌仍是当前在途请求时才清除 loading。
    /// - Returns: true = 仍是当前请求（已清除 loading，结果允许写回）；false = 已被新请求取代（忽略）。
    @discardableResult
    mutating func finish(_ token: LyricsLoadToken) -> Bool {
        guard current?.token == token else { return false }
        current = nil
        return true
    }

    /// 作废在途请求并立刻结束 loading（曲目切到无曲目 / 页面放弃加载）。
    mutating func cancelAll() {
        current = nil
    }
}
