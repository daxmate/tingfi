//
//  NowPlayingInfoBuilderTests.swift
//  TingFiTests
//
//  覆盖率批次 A：PlayerEngine+NowPlaying 的「发布契约」。
//
//  为什么需要：锁屏 / 控制中心 / CarPlay 读的是 MPNowPlayingInfoCenter 里的这份
//  字典，写错了在 App 内完全看不出来（UI 一切正常），只有车机和锁屏是空白/错乱。
//  真实踩过的形状：
//    · 2026-11-19 CarPlay 封面空白：补发时「读旧字典只改 artwork」→ 半份字典把
//      title/duration 一起冲掉 ⇒ 现在每次发布都从字段快照重建完整字典。
//    · 无曲目时不主动清空 → 锁屏留着上一首的残影。
//
//  口径：dictionary 是纯函数，直接断言键集（固定键必在、可选键有值才追加）；
//  发布路径用 PlayerEngine(dependencies:) 的替身实例跑真实 updateNowPlayingInfoEnhanced，
//  只断言 MPNowPlayingInfoCenter 的可读结果。
//
// target: ios-only
//
import MediaPlayer
import Testing
@testable import TingFi
import UIKit

@MainActor
@Suite(.serialized)
struct NowPlayingInfoBuilderTests {
    private func makeEngine() -> PlayerEngine {
        let stub = RecordingPlaybackStub()
        return PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: stub,
            audioSession: stub,
            telemetry: stub,
            routing: stub
        ))
    }

    @MainActor
    private enum PublishWait {
        static func until(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }
    }

    private func makeFields(
        rate: Double = 1.0,
        artwork: MPMediaItemArtwork? = nil
    ) -> NowPlayingInfoFields {
        NowPlayingInfoFields(
            title: "标题",
            artist: "歌手",
            duration: 245,
            elapsed: 12.5,
            rate: rate,
            queueCount: 5,
            queueIndex: 2,
            trackNumber: 7,
            artwork: artwork
        )
    }

    // MARK: - 字典键集

    @Test("字典：固定键齐全且取值正确，playbackRate 跟随传入值")
    func dictionaryBuildsFullFixedKeys() {
        let info = NowPlayingInfoBuilder.dictionary(makeFields(rate: 1.0))

        #expect(info[MPMediaItemPropertyTitle] as? String == "标题")
        #expect(info[MPMediaItemPropertyArtist] as? String == "歌手")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 245)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 12.5)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 5)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int == 2)
        #expect(info[MPMediaItemPropertyAlbumTrackNumber] as? Int == 7)
        // 挡的是：暂停时把「默认速率」也改成 0 → 车机进度条不推进却停不住。
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.0)
    }

    @Test("字典：可选字段无值时整键不出现（不写 nil 占位）")
    func dictionaryOmitsNilFields() {
        var fields = makeFields()
        fields.artist = nil
        fields.queueIndex = nil
        fields.trackNumber = nil
        fields.artwork = nil

        let info = NowPlayingInfoBuilder.dictionary(fields)

        // 挡的是：把 nil 写成 NSNull/空串 → 锁屏显示空白行或 0 秒。
        #expect(info[MPMediaItemPropertyArtist] == nil)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] == nil)
        #expect(info[MPMediaItemPropertyAlbumTrackNumber] == nil)
        #expect(info[MPMediaItemPropertyArtwork] == nil)
        #expect(info.count == 6, "固定键恰好 6 个")
    }

    @Test("字典：暂停态 rate = 0，elapsed 保留当前位置")
    func dictionaryCarriesPausedRate() {
        var fields = makeFields(rate: 0.0)
        fields.elapsed = 61

        let info = NowPlayingInfoBuilder.dictionary(fields)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 61)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.0)
    }

    @Test("占位封面：是真实方形图（诊断 side = 512，发布不会带空图）")
    func placeholderArtworkIsRealImage() {
        // 挡的是：占位图构造失败 → artwork 键带一张取不出的图，车机显示空白。
        #expect(PlayerEngine.artworkSide(PlayerEngine.placeholderArtwork) == 512)
    }

    // MARK: - 真实发布路径

    @Test("发布（播放中）：曲子信息 + rate=1 + artwork 键必在")
    func publishPlayingIncludesArtwork() async {
        let engine = makeEngine()
        let track = Track(stableId: "np-1", title: "Song", path: "/tmp/np-1.flac")
        engine.currentTrack = track
        engine.duration = 245
        engine.playbackTime = 12.5
        engine.playbackQueue = [track]
        engine.currentIndex = 0
        engine.isPlaying = true
        engine.playbackState = .playing

        engine.updateNowPlayingInfoEnhanced()

        let published = await PublishWait.until {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Song"
        }
        #expect(published, "主队列异步发布必须落到 MPNowPlayingInfoCenter")

        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 245)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 12.5)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 1)
        // 挡的是 2026-11-19 的 CarPlay 空白：任何一次发布都必须带 artwork 键。
        #expect(info[MPMediaItemPropertyArtwork] != nil, "发布必须始终带 artwork 键（无封面用占位图）")
        #expect(MPNowPlayingInfoCenter.default().playbackState == .playing)
    }

    @Test("发布（暂停）：同一份字段重建，rate 归 0、playbackState = paused")
    func publishPausedUpdatesRate() async {
        let engine = makeEngine()
        let track = Track(stableId: "np-2", title: "Paused Song", path: "/tmp/np-2.flac")
        engine.currentTrack = track
        engine.duration = 200
        engine.playbackTime = 61
        engine.isPlaying = false
        engine.playbackState = .paused
        // 先发一次播放态，再发暂停态：验证「重发是整份重建」而不是增量补丁。
        engine.isPlaying = true
        engine.updateNowPlayingInfoEnhanced()
        _ = await PublishWait.until {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0
        }

        engine.isPlaying = false
        engine.updateNowPlayingInfoEnhanced()

        let paused = await PublishWait.until {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0
        }
        #expect(paused)
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        // 挡的是：暂停只改 rate 却丢了 title/duration（CarPlay 重读成空白）。
        #expect(info[MPMediaItemPropertyTitle] as? String == "Paused Song")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 200)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 61)
        #expect(MPNowPlayingInfoCenter.default().playbackState == .paused)
    }

    @Test("发布（无曲目）：主动清空，锁屏不留上一首残影")
    func publishWithoutTrackClearsInfo() async {
        let engine = makeEngine()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "上一首"]

        engine.updateNowPlayingInfoEnhanced()

        let cleared = await PublishWait.until { MPNowPlayingInfoCenter.default().nowPlayingInfo == nil }
        // 挡的是：切空队列 / 停播后锁屏仍显示上一首且能点播。
        #expect(cleared)
    }
}
