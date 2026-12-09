//
//  LyricAlignmentWindowTests.swift
//  TingFiTests
//
//  对齐窗口 → 文件内音频范围的纯判定：CUE 分轨只分析本曲，普通曲目整文件。
//

import Foundation
import Testing

@testable import TingFi

struct LyricAlignmentWindowTests {
    @Test("CUE 分轨：start=237 / end=444.36 → 文件内 237–444.36")
    func cueWindowRange() {
        let window = TrackPlaybackWindow(start: 237, end: 444.36)

        let range = LyricAlignmentWindow.audioRange(for: window, fileDuration: 675.96)

        #expect(range == LyricAlignmentAudioRange(start: 237, end: 444.36))
        #expect(abs((range?.duration ?? 0) - 207.36) < 0.001)
    }

    @Test("end=nil → 到文件末尾（按真实时长封顶）")
    func openEndedWindow() {
        let window = TrackPlaybackWindow(start: 237, end: nil)

        let range = LyricAlignmentWindow.audioRange(for: window, fileDuration: 675.96)

        #expect(range == LyricAlignmentAudioRange(start: 237, end: 675.96))
    }

    @Test("end 越过文件末尾 → 按真实时长封顶")
    func clampedWindowEnd() {
        let window = TrackPlaybackWindow(start: 600, end: 800)

        let range = LyricAlignmentWindow.audioRange(for: window, fileDuration: 675.96)

        #expect(range == LyricAlignmentAudioRange(start: 600, end: 675.96))
    }

    @Test("start 越过文件末尾 → 无可用音频")
    func outOfBoundsWindow() {
        let window = TrackPlaybackWindow(start: 700, end: 900)

        #expect(LyricAlignmentWindow.audioRange(for: window, fileDuration: 675.96) == nil)
        // 文件时长未知也不能当成整文件：窗口存在即必须落在文件内。
        #expect(LyricAlignmentWindow.audioRange(for: window, fileDuration: 0) == nil)
    }

    @Test("普通曲目（无窗口）→ 整文件 0–文件时长")
    func fullFileRange() {
        let range = LyricAlignmentWindow.audioRange(for: nil, fileDuration: 200)

        #expect(range == LyricAlignmentAudioRange(start: 0, end: 200))
    }
}
