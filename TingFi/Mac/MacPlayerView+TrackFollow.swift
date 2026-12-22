//
//  MacPlayerView+TrackFollow.swift
//  TingFi
//
//  macOS 播放页的「展示曲目跟随」异步写回：封面 / 歌词 / 收藏 / 跟唱行。
//  独立成文件：MacPlayerView.swift 已逼近 600 行结构预算（scripts/check-structural-budget.sh）；
//  同时这里是切歌竞态守卫的唯一接线点（判定在 TrackScopedResultGate）。
//
//  为什么每个 await 后都要复核：SwiftUI 切歌会取消旧 .task(id:)，但取消不会中断已经挂起在
//  await 中的 getArtwork / getLyrics；旧任务恢复后必须丢弃，否则旧封面 / 旧歌词会盖掉新曲目。
//  当前曲目自己的结果（含 nil = 无封面/无歌词要清掉旧值）照常写回。
//
// target: mac-only（与 MacPlayerView 同一个 TingFiMac target）
//

import Foundation

extension MacPlayerView {
    /// 展示曲目切换（或空闲占位解析完成）时加载：封面 + 收藏 + 歌词 + 跟唱注入。
    func loadDisplayTrack() async {
        let track = displayTrack
        guard let track else {
            // 无展示曲目：作废在途歌词请求并立刻结束加载（否则面板会停在「正在加载歌词」）
            lyricsLoad.cancelAll()
            artwork = nil
            artworkTrackId = nil
            lyrics = nil
            favoriteIds = []
            // 跟唱：无曲目时清空歌词注入 + 清 AB（对齐 iOS PlayerView 切歌语义）
            karaoke.setLyrics([])
            karaoke.resetForNewTrack()
            return
        }
        let gate = TrackScopedResultGate(trackId: track.stableId)
        // 歌词加载态归本次请求所有：任何出口（守卫早退 / 取消 / 切歌）都由 defer 交还，
        // 不会再出现 lyricsLoading 停在 true 的情况（生命周期唯一实现见 LyricsLoadState）。
        let token = lyricsLoad.begin(trackId: track.stableId)
        defer { lyricsLoad.finish(token) }

        let art = await services.artworkManager.getArtwork(for: track)
        guard gate.accepts(currentTrackId: displayTrack?.stableId), lyricsLoad.isCurrent(token) else { return }
        artwork = art
        artworkTrackId = gate.trackId
        if art == nil {
            // 封面为空的现场日志：区分「取不到图」与「图来晚了」时看这一行
            // （2026-12-09 用户反馈：明明有刮削封面，偶尔显示不出来）。
            AppLog.warn(.general, "⚠️ macOS 播放页封面为空: \(track.displayTitle)（\(track.path))")
        }
        // 切歌时刷新当前曲目的收藏状态
        favoriteIds = Set((try? appCoordinator.getFavorites()) ?? [])

        // 歌词：优先缓存/本地，在线搜索失败不阻塞 UI（跟 iOS 语义一致）
        let loadedLyrics = await services.lyricsManager.getLyrics(for: track)
        guard lyricsLoad.finish(token), gate.accepts(currentTrackId: displayTrack?.stableId) else { return }
        lyrics = loadedLyrics
        // 跟唱：歌词行注入（句末自动停/单句循环/AB/上一句下一句依赖；对齐 iOS PlayerView:829）
        // 空闲占位不注入：静态歌词不得被 karaoke tick 驱动（无高亮、不滚动）。
        karaoke.setLyrics(isIdlePlaceholder ? [] : karaokeLines(loadedLyrics))
    }

    /// 当前展示曲目标签被刮削保存（封面 forceRefreshArtwork 重写）后重拉封面。
    /// 通知按展示曲目匹配（含空闲「上次播放」占位）；await 后复核当前曲目，旧结果丢弃。
    func handleArtworkRefreshed(_ notification: Notification) {
        guard let displayed = displayTrack,
              (notification.object as? String) == displayed.stableId else { return }
        let gate = TrackScopedResultGate(trackId: displayed.stableId)
        Task {
            let art = await services.artworkManager.getArtwork(for: displayed)
            guard gate.accepts(currentTrackId: displayTrack?.stableId) else { return }
            artwork = art
            artworkTrackId = gate.trackId
            if art == nil {
                AppLog.warn(.general, "⚠️ macOS 播放页封面为空: \(displayed.displayTitle)（\(displayed.path))")
            }
        }
    }

    /// 跟唱行注入的唯一取数口：先套逐行偏移（T3），再套整首偏移（T3.1），交给 KaraokeController。
    /// （歌词面板、控制条、句末判定共用同一条时间轴。）
    func karaokeLines(_ lyrics: Lyrics?) -> [LyricsLine] {
        let lineAdjusted = lineOffsetStore.adjustedLines(
            lyrics?.syncedLyrics ?? [],
            trackKey: track?.stableId
        )
        return songOffsetStore.adjustedLines(lineAdjusted, trackKey: track?.stableId)
    }

    /// 重取当前曲目歌词（对齐 / 恢复后由 .lyricsDidChange 触发）；旧曲目结果丢弃。
    func reloadLyrics() {
        guard let track else { return }
        let gate = TrackScopedResultGate(trackId: track.stableId)
        // 已有歌词可显示时静默重取（不把面板遮成加载卡）；无歌词时走同一条加载态生命周期
        let token = lyricsLoad.begin(trackId: track.stableId, showsLoading: lyrics == nil)
        Task {
            defer { lyricsLoad.finish(token) }
            let updated = await services.lyricsManager.getLyrics(for: track)
            guard lyricsLoad.finish(token), gate.accepts(currentTrackId: displayTrack?.stableId) else { return }
            lyrics = updated
            karaoke.setLyrics(karaokeLines(updated))
        }
    }
}
