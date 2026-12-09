//
//  LyricAlignmentWindow.swift
//  TingFi
//
//  对齐窗口 → 文件内音频范围（纯逻辑，可单测）。
//
//  背景（B2 CUE 分轨）：虚拟曲目的 path 指向整轨文件，曲目时长只是其中一段。
//  ASR 必须只解码 [start, end] 这一段，产出的 token 时间才是「曲目内相对时间」，
//  与 LyricAlignmentAligner.align(duration:) 同一基准；否则第 2 首以后的 token
//  落在 237s… 的文件绝对时间上，被当成「超出时长」而丢弃。
//

import Foundation

/// 对齐要送进 ASR 的文件内音频范围（秒，相对文件 0）。
struct LyricAlignmentAudioRange: Equatable, Sendable {
    /// 文件内起点。
    let start: TimeInterval
    /// 文件内终点。
    let end: TimeInterval

    /// 范围时长（秒）。
    var duration: TimeInterval {
        max(0, end - start)
    }
}

/// 曲目播放窗口 → 对齐音频范围。
enum LyricAlignmentWindow {
    /// 计算对齐要分析的文件内音频范围。
    ///
    /// - Parameters:
    ///   - window: CUE 播放窗口；nil = 普通曲目（整文件）。
    ///   - fileDuration: 文件真实时长（秒）。
    /// - Returns: nil = 该窗口没有可分析音频（起点越过文件末尾 / 时长非正）。
    static func audioRange(
        for window: TrackPlaybackWindow?,
        fileDuration: TimeInterval
    ) -> LyricAlignmentAudioRange? {
        guard let window else {
            guard fileDuration > 0 else { return nil }
            return LyricAlignmentAudioRange(start: 0, end: fileDuration)
        }
        // 口径复用 TrackPlaybackWindow：end=nil 到文件末尾，并按真实时长封顶。
        guard window.length(fileDuration: fileDuration) > 0 else { return nil }
        let end = min(window.end ?? fileDuration, fileDuration)
        return LyricAlignmentAudioRange(start: window.start, end: end)
    }
}
