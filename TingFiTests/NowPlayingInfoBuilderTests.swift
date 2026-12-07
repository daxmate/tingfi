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
    /// 信息中心替身（Q7-2 B4 注入缝）：只记录发布结果，不碰真实 MPNowPlayingInfoCenter。
    /// 为什么必须注入：真实中心是系统单例，写入到可读回由系统异步落盘；2026-12-07 全量并发
    /// 测试下 2s 窗口偶发读不到新值，同一条用例连红三次。注入后发布路径原样执行、结果确定。
    @MainActor
    final class RecordingInfoCenter: NowPlayingInfoCenterPublishing {
        private(set) var publishCount = 0
        var nowPlayingInfo: [String: Any]? {
            didSet { publishCount += 1 }
        }

        var playbackState: MPNowPlayingPlaybackState = .unknown
    }

    private func makeEngine(infoCenter: RecordingInfoCenter? = nil) -> PlayerEngine {
        let stub = RecordingPlaybackStub()
        let engine = PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: stub,
            audioSession: stub,
            telemetry: stub,
            routing: stub
        ))
        if let infoCenter {
            engine.nowPlayingSeams = NowPlayingInjectionSeams(
                infoCenter: infoCenter,
                remoteCommands: nil,
                artwork: nil,
                homeWidget: nil
            )
        }
        return engine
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
        let center = RecordingInfoCenter()
        let engine = makeEngine(infoCenter: center)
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
            center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Song"
        }
        #expect(published, "主队列异步发布必须落到信息中心")

        let info = center.nowPlayingInfo ?? [:]
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 245)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 12.5)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 1)
        // 挡的是 2026-11-19 的 CarPlay 空白：任何一次发布都必须带 artwork 键。
        #expect(info[MPMediaItemPropertyArtwork] != nil, "发布必须始终带 artwork 键（无封面用占位图）")
        #expect(center.playbackState == .playing)
    }

    @Test("发布（暂停）：同一份字段重建，rate 归 0、playbackState = paused")
    func publishPausedUpdatesRate() async {
        let center = RecordingInfoCenter()
        let engine = makeEngine(infoCenter: center)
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
            center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0
        }

        engine.isPlaying = false
        engine.updateNowPlayingInfoEnhanced()

        let paused = await PublishWait.until {
            center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0
        }
        #expect(paused, "暂停发布必须整份重建并把 rate 归 0")
        let info = center.nowPlayingInfo ?? [:]
        // 挡的是：暂停只改 rate 却丢了 title/duration（CarPlay 重读成空白）。
        #expect(info[MPMediaItemPropertyTitle] as? String == "Paused Song")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 200)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 61)
        #expect(center.playbackState == .paused)
    }

    @Test("发布（无曲目）：主动清空，锁屏不留上一首残影")
    func publishWithoutTrackClearsInfo() async {
        let center = RecordingInfoCenter()
        let engine = makeEngine(infoCenter: center)
        center.nowPlayingInfo = [MPMediaItemPropertyTitle: "上一首"]

        engine.updateNowPlayingInfoEnhanced()

        let cleared = await PublishWait.until { center.nowPlayingInfo == nil }
        // 挡的是：切空队列 / 停播后锁屏仍显示上一首且能点播。
        #expect(cleared)
    }

    // MARK: - 封面尺寸与来源判定（R3-A）

    /// 造一张指定尺寸的真图封面（artworkSide 走 requestHandler 取回捕获图）。
    private func makeArtwork(width: CGFloat, height: CGFloat) -> MPMediaItemArtwork {
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    @Test("artworkSide：非方图取宽度、空图时为 0（诊断不能靠猜）")
    func artworkSideMeasuresRealImage() {
        // 挡的是：用 boundsSize / 高度代替真实图宽 → 日志里的 side 与实际上屏尺寸对不上，
        // 真机排查「车机封面被裁」时被误导。
        #expect(PlayerEngine.artworkSide(makeArtwork(width: 300, height: 200)) == 300)
        #expect(PlayerEngine.artworkSide(makeArtwork(width: 128, height: 128)) == 128)

        // 空图（0×0）：requestHandler 本身不返回 nil，解码失败在上游已变成空图/占位图。
        let emptyArtwork = MPMediaItemArtwork(boundsSize: CGSize(width: 64, height: 64)) { _ in UIImage() }
        // 挡的是：拿不到真图时按 boundsSize 报尺寸（假数据掩盖「封面解码失败」）。
        #expect(PlayerEngine.artworkSide(emptyArtwork) == 0)
    }

    @Test("字典：带封面时 artwork 键连同其余固定键一起写入（整份重建，不是补丁）")
    func dictionaryIncludesArtworkKey() {
        var fields = makeFields()
        let artwork = makeArtwork(width: 64, height: 64)
        fields.artwork = artwork

        let info = NowPlayingInfoBuilder.dictionary(fields)

        // 挡的是：补发封面时只改 artwork 键、把 title/时长丢掉（2026-11-19 CarPlay 空白）。
        #expect(info[MPMediaItemPropertyArtwork] != nil)
        #expect(info.count == 10, "固定 6 键 + 可选 4 键（artist/queueIndex/trackNumber/artwork）")
        #expect(info[MPMediaItemPropertyTitle] as? String == "标题")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 245)
    }

    @Test("发布封面判定：缓存命中走 cached，并把这张记成「上一曲封面」")
    func resolveArtworkPrefersCached() {
        let engine = makeEngine()
        let track = Track(stableId: "cov-r3a-cached", title: "Cached", path: "/tmp/c.flac")
        let artwork = makeArtwork(width: 96, height: 96)
        engine.cachedArtwork = artwork
        engine.cachedArtworkTrackId = track.stableId

        let resolution = engine.resolveArtworkForPublication(track: track)

        // 挡的是：本曲封面已在内存却回退占位图（锁屏闪一下灰块）。
        #expect(resolution.source == .cached)
        #expect(ObjectIdentifier(resolution.artwork) == ObjectIdentifier(artwork))
        // 命中缓存必须刷新 lastResolvedArtwork，下一首切歌时才有兜底图可用。
        #expect(engine.lastResolvedArtwork.map(ObjectIdentifier.init) == ObjectIdentifier(artwork))
    }

    @Test("发布封面判定：本曲确无内嵌封面 → 占位图，绝不借用上一曲封面")
    func resolveArtworkUsesPlaceholderWhenNoEmbeddedArt() {
        let engine = makeEngine()
        let previous = makeArtwork(width: 80, height: 80)
        engine.lastResolvedArtwork = previous
        // hasEmbeddedArt = false：本曲本来就没封面，timedOut 语义不成立。
        let track = Track(stableId: "cov-r3a-plain", title: "Plain", path: "/tmp/p.flac")

        let resolution = engine.resolveArtworkForPublication(track: track)

        // 挡的是：把上一首封面永久钉在本曲上（锁屏/CarPlay 显示错封面）。
        #expect(resolution.source == .placeholder)
        #expect(!resolution.timedOut)
        #expect(ObjectIdentifier(resolution.artwork) == ObjectIdentifier(PlayerEngine.placeholderArtwork))
    }

    @Test("发布封面判定：本曲有内嵌封面但真图未到 → 上一曲封面兜底，等真图补发")
    func resolveArtworkFallsBackToPreviousWhileLoading() {
        let engine = makeEngine()
        let previous = makeArtwork(width: 80, height: 80)
        engine.lastResolvedArtwork = previous
        let track = Track(stableId: "cov-r3a-art", title: "Art", path: "/tmp/a.flac", hasEmbeddedArt: true)

        let resolution = engine.resolveArtworkForPublication(track: track)

        // 挡的是：超时直接上占位图（本曲确有过封面，用上一曲图比灰块更连贯）。
        #expect(resolution.source == .previousTrack)
        #expect(resolution.timedOut)
        #expect(ObjectIdentifier(resolution.artwork) == ObjectIdentifier(previous))
    }

    @Test("切歌清理：清缓存与在途任务，但保留上一曲封面（发布兜底要用）")
    func resetCachesKeepsPreviousArtwork() {
        let engine = makeEngine()
        let previous = makeArtwork(width: 72, height: 72)
        engine.cachedArtwork = makeArtwork(width: 72, height: 72)
        engine.cachedArtworkTrackId = "cov-r3a-old"
        engine.lastResolvedArtwork = previous
        let generationBefore = engine.artworkLoadGeneration

        engine.resetNowPlayingCachesForTrackChange()

        // 挡的是：切歌时把「上一曲封面」一起清掉 → 新曲真图未到时锁屏空白。
        #expect(engine.cachedArtworkTrackId == nil)
        #expect(engine.cachedArtwork == nil)
        #expect(engine.lastResolvedArtwork.map(ObjectIdentifier.init) == ObjectIdentifier(previous))
        // 代际必须 +1：旧曲迟到的封面结果要能按代际丢弃。
        #expect(engine.artworkLoadGeneration == generationBefore + 1)
    }

    @Test("首次发布等待：本曲封面已在缓存 → 立即返回，不再起解析任务")
    func awaitFirstArtworkReturnsImmediatelyWhenCached() async {
        let engine = makeEngine()
        let track = Track(stableId: "cov-r3a-fast", title: "Fast", path: "/tmp/f.flac")
        engine.currentTrack = track
        engine.cachedArtwork = makeArtwork(width: 64, height: 64)
        engine.cachedArtworkTrackId = track.stableId

        await engine.awaitFirstArtworkForCurrentTrack()

        // 挡的是：命中缓存仍起后台解析 → 每次发布都重解一遍大图（首播卡顿）。
        #expect(engine.artworkLoadTask == nil)
        #expect(engine.artworkLoadTaskTrackId == nil)
    }

    @Test("后台挂起：isInBackground 时不启动 UI 定时器（防后台重绘被 watchdog 杀）")
    func startPlaybackTimerSkippedInBackground() {
        let engine = makeEngine()
        engine.isPlaying = true

        engine.suspendUITimersForBackground()
        engine.startPlaybackTimer()

        // 挡的是：后台仍起 0.25s SwiftUI 重绘定时器 → CPU 尖峰被系统杀掉。
        #expect(engine.isInBackground)
        #expect(engine.playbackTimer == nil)
    }
}
