//
//  TrackPlaybackWindow.swift
//  TingFi
//
//  CUE 虚拟曲目的播放窗口（纯逻辑，可单测）：把「文件内绝对时间」与
//  「曲目内相对时间（0 = 本曲起点）」互相换算。
//
//  口径（B2 CUE 分轨）：
//  · start = INDEX 01（或 00）；end = 同 FILE 下一首起点；end 为 nil = 到文件末尾。
//  · 对外暴露的时长 / 进度 / seek 全部按 (end - start) 计算（曲目内相对时间）。
//  · 没有 startOffset 的普通曲目没有窗口（整文件播放）。
//

import Foundation

struct TrackPlaybackWindow: Equatable, Sendable {
    /// 文件内起点（秒）。
    let start: TimeInterval
    /// 文件内终点（秒）；nil = 到文件末尾。
    let end: TimeInterval?

    init(start: TimeInterval, end: TimeInterval?) {
        self.start = max(0, start)
        if let end, end > self.start {
            self.end = end
        } else {
            self.end = nil
        }
    }

    /// 曲目行是否带 cue 窗口（start_offset 非空）。普通曲目 → nil。
    init?(track: Track) {
        guard let startOffset = track.startOffset else { return nil }
        self.init(start: startOffset, end: track.endOffset)
    }

    static func from(track: Track?) -> TrackPlaybackWindow? {
        guard let track else { return nil }
        return TrackPlaybackWindow(track: track)
    }

    /// 窗口时长（以文件真实时长封顶；窗口起点越过文件末尾 = 0）。
    func length(fileDuration: TimeInterval) -> TimeInterval {
        let end = min(self.end ?? fileDuration, fileDuration)
        return max(0, end - start)
    }

    /// 曲目内时间 → 文件内时间。
    func filePosition(forTrackTime trackTime: TimeInterval) -> TimeInterval {
        start + max(0, trackTime)
    }

    /// 文件内时间 → 曲目内时间（负数归零；不在此上封顶，封顶由调用方按时长做）。
    func trackTime(forFilePosition filePosition: TimeInterval) -> TimeInterval {
        max(0, filePosition - start)
    }

    /// 曲目内时间封顶到窗口时长。
    func clampTrackTime(_ trackTime: TimeInterval, fileDuration: TimeInterval) -> TimeInterval {
        min(max(0, trackTime), length(fileDuration: fileDuration))
    }

    /// 文件内时间是否已到窗口终点（用于 SFB 这类没有段长控制的引擎）。
    func reachedEnd(filePosition: TimeInterval) -> Bool {
        guard let end else { return false }
        return filePosition >= end
    }
}
