//
//  TrackPlaybackWindowTests.swift
//  TingFiTests
//
//  CUE 虚拟曲目播放窗口（纯逻辑）：时长按 (end - start)、文件内位置 ↔ 曲目内时间
//  换算、seek 封顶、窗口终点判定。
//

import Foundation
import Testing

@testable import TingFi
struct TrackPlaybackWindowTests {
    private func makeTrack(start: Double?, end: Double?) -> Track {
        Track(
            stableId: "s",
            albumId: nil,
            artistId: nil,
            title: "T",
            genre: nil,
            trackNo: 1,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "album.flac",
            fileSize: nil,
            modificationDate: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false,
            startOffset: start,
            endOffset: end
        )
    }

    @Test("普通曲目（无 startOffset）→ 没有窗口")
    func plainTrackHasNoWindow() {
        #expect(TrackPlaybackWindow(track: makeTrack(start: nil, end: nil)) == nil)
    }

    @Test("窗口时长 = end - start；末曲按文件时长封顶")
    func windowLength() {
        let bounded = TrackPlaybackWindow(start: 10, end: 25)
        #expect(bounded.length(fileDuration: 100) == 15)

        let last = TrackPlaybackWindow(start: 70, end: nil)
        #expect(last.length(fileDuration: 100) == 30)
    }

    @Test("end 超过文件时长 / 起点越界：时长不出现负数")
    func lengthClampedToFileDuration() {
        let beyond = TrackPlaybackWindow(start: 90, end: 200)
        #expect(beyond.length(fileDuration: 100) == 10)

        let pastEOF = TrackPlaybackWindow(start: 120, end: nil)
        #expect(pastEOF.length(fileDuration: 100) == 0)
    }

    @Test("end <= start 视为无效，回落「到文件末尾」")
    func invalidEndBecomesOpenEnded() {
        let window = TrackPlaybackWindow(start: 10, end: 10)
        #expect(window.end == nil)
        #expect(window.length(fileDuration: 30) == 20)
    }

    @Test("曲目内时间 ↔ 文件内时间：seek 到 0 等于窗口起点")
    func positionRoundTrip() {
        let window = TrackPlaybackWindow(start: 42.5, end: 100)
        #expect(window.filePosition(forTrackTime: 0) == 42.5)
        #expect(window.filePosition(forTrackTime: 7.5) == 50)
        #expect(window.trackTime(forFilePosition: 42.5) == 0)
        #expect(window.trackTime(forFilePosition: 50) == 7.5)
        // 文件位置早于窗口起点（异常输入）→ 0，不出现负进度
        #expect(window.trackTime(forFilePosition: 1) == 0)
    }

    @Test("seek 进度按窗口时长封顶")
    func clampTrackTime() {
        let window = TrackPlaybackWindow(start: 60, end: 90)
        #expect(window.clampTrackTime(-5, fileDuration: 200) == 0)
        #expect(window.clampTrackTime(10, fileDuration: 200) == 10)
        #expect(window.clampTrackTime(99, fileDuration: 200) == 30)
    }

    @Test("到达窗口终点 → 一曲结束（不依赖文件 EOF）")
    func reachedEnd() {
        let window = TrackPlaybackWindow(start: 10, end: 20)
        #expect(!window.reachedEnd(filePosition: 19.9))
        #expect(window.reachedEnd(filePosition: 20))
        #expect(window.reachedEnd(filePosition: 20.1))

        let openEnded = TrackPlaybackWindow(start: 10, end: nil)
        #expect(!openEnded.reachedEnd(filePosition: 999))
    }
}
