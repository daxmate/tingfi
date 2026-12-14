//
//  MacPlayerView+LyricsTimeline.swift
//  TingFi
//
//  macOS 播放页的歌词时间轴分片：对齐入口判据 / 动作（T2 时代从 MacPlayerView 原样搬出）。
//
//  为什么独立成文件：MacPlayerView.swift 已逼近 600 行结构预算（scripts/check-structural-budget.sh），
//  T3.1「歌词调整条」需要在主片接线（闭包注入 + 整首偏移通知），先把同主题的对齐 helper
//  移到本文件腾出空间。**纯搬家，无行为变化。**
//
// target: mac-only（与 MacPlayerView 同一个 TingFiMac target）
//

import AppKit
import Foundation

extension MacPlayerView {
    // MARK: - 歌词时间轴对齐

    /// 入口不可用原因（nil = 可用）：系统不支持 / 文件缺失 / 时长未知，供视图置灰 + tooltip。
    /// 无当前曲目 → nil（入口本身不显示）。
    var alignTimelineUnavailableReason: String? {
        guard let track else { return nil }
        let audioExists = !track.path.isEmpty
            && FileManager.default.fileExists(atPath: LibraryRoot.absolutePath(forStoredPath: track.path))
        return LyricAlignmentFeature.offerUnavailableReason(track: track, fileExists: audioExists)?.message
    }

    var hasAlignedLyricsTimeline: Bool {
        guard let track else { return false }
        return LyricAlignmentFeature.isAligned(stableId: track.stableId)
    }

    /// 取歌词 → 复核判据 → 交给 controller（进度 / 结果 sheet 挂在主视图）。
    func startLyricAlignment() {
        guard let track else { return }
        Task { await LyricAlignmentActions.startAlignment(for: track) }
    }

    func revertLyricAlignment() {
        guard let track else { return }
        LyricAlignmentActions.revertAlignment(for: track)
    }
}
