//
//  LyricAlignmentActions.swift
//  TingFi
//
//  视图层的动作入口：视图不得直连单例（TingFiTests/ViewSharedSingletonContractTests.swift），
//  所以「取歌词 → 复核判据 → 交给 controller」全部收敛到本文件的非视图类型里。
//

import Foundation

@MainActor
enum LyricAlignmentActions {
    /// 供进度 sheet 宿主注入的 controller 实例（视图只拿实例，不写 `.shared`）。
    static var controller: LyricAlignmentController { LyricAlignmentController.shared }

    /// 视图层按钮可用性（与 startAlignment 的守门同源，视图不再各拼判据）：
    /// 系统能力 + 本地文件 + 时长 + 传入的当前歌词是否有同步行。
    static func canOfferTimelineAnalysis(
        for track: Track,
        lyrics: Lyrics?,
        environment: WebDAVPlaybackEnvironment? = nil
    ) -> Bool {
        LyricAlignmentFeature.canOfferTimelineAnalysis(
            track: track,
            fileExists: audioFileExists(for: track, environment: environment),
            lyrics: lyrics
        )
    }

    /// 音频文件是否真实存在（对齐入口唯一判据来源）。
    /// 本地行：track.path 是存储形态（相对 Documents/Music），经 LibraryRoot 解析；
    /// WebDAV 行：track.path 是远端相对路径，统一经 WebDAVTrackLocator 取本地缓存文件
    /// （仅缓存命中；**不触发下载**——入口前提是正在播放且已缓存，未命中返回 false）。
    /// 空串不解析。
    static func audioFileExists(
        for track: Track,
        environment: WebDAVPlaybackEnvironment? = nil
    ) -> Bool {
        WebDAVTrackLocator.existingLocalURL(for: track, environment: environment) != nil
    }

    /// 入口点击（播放页 / 跟唱条共用）：先给即时反馈，可跑才真的开跑。
    /// 判据唯一来源 = `LyricAlignmentFeature.entryNotice`（视图不再各拼一套）。
    static func handleEntryTap(for track: Track, lyrics: Lyrics?, lyricsLoading: Bool) {
        let controller = LyricAlignmentController.shared
        guard let notice = LyricAlignmentFeature.entryNotice(
            track: track,
            lyrics: lyrics,
            lyricsLoading: lyricsLoading,
            isRunning: controller.isRunning
        ) else { return }
        controller.showEntryNotice(notice)
        // 只有「准备中」才继续开跑；其余提示完即止（不静默、也不进对齐流程）。
        guard notice == .preparing else { return }
        Task { await startAlignment(for: track) }
    }

    /// 当前曲目是否已有对齐产物（按钮「已对齐过」状态刷新；判据仍在 LyricAlignmentFeature）。
    static func isAligned(for track: Track?) -> Bool {
        guard let track else { return false }
        return LyricAlignmentFeature.isAligned(stableId: track.stableId)
    }

    /// 对齐某首歌：歌词取不到 / 判据不满足 → 记一条可读失败文案（sheet 展示）。
    static func startAlignment(for incoming: Track) async {
        // 播放页 / 播放队列里的实例可能是缺 cue 列的旧快照 → 先用库里的权威行做全部判定。
        let track = authoritativeTrack(for: incoming)
        let fileExists = audioFileExists(for: track)
        // 先给准确原因（不支持系统 / 文件缺失 / 时长未知），否则会误报「没有可对齐的歌词」。
        if let reason = LyricAlignmentFeature.offerUnavailableReason(track: track, fileExists: fileExists) {
            LyricAlignmentController.shared.fail(message: reason.message)
            return
        }
        guard let lyrics = await LyricsManager.shared.getLyrics(for: track),
              LyricAlignmentFeature.canAlign(track: track, lyrics: lyrics, fileExists: fileExists)
        else {
            LyricAlignmentController.shared.fail(message: "lyrics.align.error.emptyLyrics".localized)
            return
        }
        await LyricAlignmentController.shared.start(track: track, lyrics: lyrics)
    }

    /// 回库取权威 Track：窗口列（startOffset / endOffset）丢失会让 ASR 去转整张专辑
    /// （真机 2026-12-09：日志没有「🎯 对齐窗口」）。取不到就沿用入参，交给 Service 兜底告警。
    /// WebDAV 曲目同理：播放解析会把 durationMs 回填到库行（WebDAVTrackLocator.ensurePlayableTrack
    /// → backfillWebDAVTrackMetadata），即使播放队列快照仍为 nil，这里回库即可拿到权威时长。
    /// fetch 可注入（单测不碰数据库），生产默认按 stableId 回库读。
    static func authoritativeTrack(
        for track: Track,
        fetch: (String) -> Track? = { try? LibraryReads.track(stableId: $0) }
    ) -> Track {
        guard let fresh = fetch(track.stableId) else { return track }
        if fresh.startOffset != track.startOffset || fresh.endOffset != track.endOffset {
            AppLog.warn(
                .general,
                "🎯 对齐曲目快照与库不一致：startOffset=\(String(describing: track.startOffset)) "
                    + "endOffset=\(String(describing: track.endOffset)) → 用库值 "
                    + "start=\(String(describing: fresh.startOffset)) end=\(String(describing: fresh.endOffset))"
            )
        }
        return fresh
    }

    /// 恢复原歌词时间轴（写盘失败只记日志：菜单路径没有结果页可展示错误）。
    static func revertAlignment(for track: Track) {
        do {
            try LyricAlignmentController.shared.revert(stableId: track.stableId)
        } catch {
            AppLog.error(.ui, "❌ Failed to revert lyric alignment: \(error)")
        }
    }
}
