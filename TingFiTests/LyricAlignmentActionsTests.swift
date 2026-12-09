//
//  LyricAlignmentActionsTests.swift
//  TingFiTests
//
//  2026-12-09 覆盖率门禁：对齐入口的「回库取权威 Track」必须在单测里可证。
//  真机回归背景：播放页 / 播放队列缓存的是旧快照，startOffset / endOffset 丢失
//  → ASR 拿整张专辑当本曲。这里锁住三条路径：
//    ① 库值与原快照一致（无告警分支）；
//    ② 库值与快照不同（用库值，真机回归路径）；
//    ③ 回库取不到（沿用入参，交给 Service 兜底告警）。
//  fetch 注入闭包，不碰真实数据库。
//

import Testing
@testable import TingFi

@MainActor
struct LyricAlignmentActionsTests {
    private func makeTrack(
        stableId: String = "lyrics-actions-test",
        startOffset: Double? = 100,
        endOffset: Double? = 200
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: "对齐入口测试",
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: 20_000,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: "Music/audio.mp3",
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            cueSourcePath: startOffset == nil ? nil : "album.cue",
            cueTrackNo: startOffset == nil ? nil : 1,
            startOffset: startOffset,
            endOffset: endOffset
        )
    }

    @Test("库值与原快照一致：原样采用库里的行")
    func usesLibraryTrackWhenOffsetsMatch() {
        let incoming = makeTrack()
        let fresh = makeTrack()

        let resolved = LyricAlignmentActions.authoritativeTrack(for: incoming) { _ in fresh }

        #expect(resolved == fresh)
        #expect(resolved.startOffset == 100)
    }

    @Test("旧快照缺窗口列：采用库值（真机 2026-12-09 回归路径）")
    func prefersLibraryOffsetsWhenSnapshotStale() {
        var stale = makeTrack(startOffset: nil, endOffset: nil)
        stale.cueSourcePath = "album.cue"
        let fresh = makeTrack(startOffset: 0, endOffset: 237)

        let resolved = LyricAlignmentActions.authoritativeTrack(for: stale) { stableId in
            #expect(stableId == stale.stableId)
            return fresh
        }

        #expect(resolved.startOffset == 0)
        #expect(resolved.endOffset == 237)
        #expect(resolved.cueSourcePath == "album.cue")
    }

    @Test("回库取不到：沿用入参，交给 Service 兜底告警")
    func fallsBackToIncomingWhenLibraryMisses() {
        let incoming = makeTrack(startOffset: nil, endOffset: nil)

        let resolved = LyricAlignmentActions.authoritativeTrack(for: incoming) { _ in nil }

        #expect(resolved == incoming)
        #expect(resolved.startOffset == nil)
    }
}
