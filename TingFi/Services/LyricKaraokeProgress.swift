//
//  LyricKaraokeProgress.swift
//  TingFi
//
//  逐字高亮的进度纯函数：给定播放时间与该行逐字时间，算「已唱到第几个有效字符」。
//
//  ⚠️ 返回值是**有效字符个数**（0…timings.count），不是显示字符串下标：
//  渲染方必须先用 `LyricAlignmentTextNormalizer.meaningfulOffsets(in:)` 把序号映射到
//  显示字形上（见 `LyricKaraokeText`）。两条链路共用同一个序号空间，否则繁简 / 标点 /
//  emoji 会让高亮位置逐字漂移。
//
//  target: 双端共享（iOS + TingFiMac，见 pbxproj Mac 白名单）
//

import Foundation

enum LyricKaraokeProgress {
    /// 已唱到的有效字符个数。
    ///
    /// - 返回 `timings` 中 `start <= time` 的**最大序号 + 1**（0…count）：
    ///   时间早于首字 → 0，晚于末字 → count。
    /// - 非单调数据（start 倒退）不会崩：按顺序扫描、取已填数的 max，
    ///   保证结果落在「前缀」语义上 —— 高亮永远从行首连续填充，不会跳字挖洞。
    /// - `timings` 为空 → nil（调用方回退整行普通渲染）。
    static func filledCount(time: TimeInterval, timings: [LyricCharTiming]) -> Int? {
        guard !timings.isEmpty else { return nil }
        var filled = 0
        for (index, timing) in timings.enumerated() where timing.start <= time {
            filled = max(filled, index + 1)
        }
        return filled
    }
}
