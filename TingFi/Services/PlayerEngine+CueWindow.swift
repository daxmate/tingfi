//
//  PlayerEngine+CueWindow.swift
//  TingFi
//
//  CUE 虚拟曲目的播放窗口接线（iOS / macOS 共用）：
//  · 对外时长 = end - start；进度 / seek / 远端信息全部按曲目内相对时间；
//  · 排段时把相对时间换算成文件绝对帧，并按窗口终点截断（到窗口终点即「一曲结束」，
//    走既有 handleTrackEnd → 自动下一首 / 循环语义）；
//  · 没有 startOffset 的普通曲目窗口为 nil，以上换算全部退化为恒等（行为零变化）。
//

import AVFoundation
import Foundation

extension PlayerEngine {
    /// 当前曲目的 CUE 播放窗口（nil = 整文件）。
    var currentCueWindow: TrackPlaybackWindow? {
        TrackPlaybackWindow.from(track: currentTrack)
    }

    func cueWindow(for track: Track?) -> TrackPlaybackWindow? {
        TrackPlaybackWindow.from(track: track)
    }

    /// 曲目对外时长：窗口长度（以整文件时长封顶）；普通曲目 = 文件时长。
    func windowDuration(for track: Track?, fileDuration: TimeInterval) -> TimeInterval {
        guard let window = cueWindow(for: track) else { return fileDuration }
        guard fileDuration > 0 else {
            return window.end.map { max(0, $0 - window.start) } ?? 0
        }
        return window.length(fileDuration: fileDuration)
    }

    /// 曲目内时间 → 文件内时间。
    func fileTime(forTrackTime time: TimeInterval, track: Track?) -> TimeInterval {
        guard let window = cueWindow(for: track) else { return time }
        return window.filePosition(forTrackTime: time)
    }

    /// 文件内时间 → 曲目内时间。
    func trackTime(forFileTime time: TimeInterval, track: Track?) -> TimeInterval {
        guard let window = cueWindow(for: track) else { return time }
        return window.trackTime(forFilePosition: time)
    }

    /// 窗口终点对应的文件帧（nil = 到文件末尾）。
    func cueEndFrame(for track: Track?, file: AVAudioFile) -> AVAudioFramePosition? {
        guard let window = cueWindow(for: track), let end = window.end else { return nil }
        let frame = AVAudioFramePosition((end * file.processingFormat.sampleRate).rounded())
        return min(max(0, frame), file.length)
    }

    /// 曲目对外时长（native / SFB 载入后统一用它覆盖 duration）。
    func applyCueDuration(for track: Track?, fileDuration: TimeInterval) -> TimeInterval {
        windowDuration(for: track, fileDuration: fileDuration)
    }
}
