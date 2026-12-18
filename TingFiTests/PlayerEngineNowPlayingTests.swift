//
//  PlayerEngineNowPlayingTests.swift
//  TingFiTests
//
//  Q7-2 B4：Now Playing 家族（+NowPlaying / +Artwork / +Widget）的副作用出口与分支回归。
//
//  为什么需要：发布直接写 MPNowPlayingInfoCenter、遥控命令直接注册 MPRemoteCommandCenter、
//  封面直接读盘并调 ArtworkManager、小组件直接调 WidgetCenter —— 测试既不该改系统媒体中心，
//  也不该起真实下载/定时器。B4 把这些出口收进 NowPlayingInjectionSeams，这里用同步替身
//  驱动每条分支，只断言「走到了哪个出口 + 引擎状态」，不复制实现。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import MediaPlayer
import Testing
@testable import TingFi
import UIKit

// MARK: - 替身

private enum B4TestError: Error {
    case injected
}

/// 信息中心替身：记录每次读写，不碰真实 MPNowPlayingInfoCenter。
@MainActor
final class B4FakeInfoCenter: NowPlayingInfoCenterPublishing {
    var nowPlayingInfo: [String: Any]? {
        didSet { infoWrites += 1 }
    }

    private(set) var infoWrites = 0

    var playbackState: MPNowPlayingPlaybackState = .stopped {
        didSet { stateWrites += 1 }
    }

    private(set) var stateWrites = 0
}

/// 遥控命令替身：只记录装配批次，测试可直接调用处理器。
@MainActor
final class B4FakeRemoteCommands: NowPlayingRemoteCommandInstalling {
    private(set) var installs: [NowPlayingRemoteCommandHandlers] = []

    var handler: NowPlayingRemoteCommandHandlers? { installs.first }

    func install(_ handlers: NowPlayingRemoteCommandHandlers) {
        installs.append(handlers)
    }
}

/// 封面替身：缓存 / 解析结果由测试决定；解析时可插入「切歌」等副作用。
@MainActor
final class B4FakeArtwork: NowPlayingArtworkSourcing {
    let placeholder: MPMediaItemArtwork

    var cached: NowPlayingCachedArtwork?
    var extractResult: MPMediaItemArtwork?
    var extractError: (any Error)?
    var onExtract: (@MainActor () -> Void)?

    private(set) var cachedLookups = 0
    private(set) var extracts = 0
    private(set) var constructed = 0

    init(placeholder: MPMediaItemArtwork) {
        self.placeholder = placeholder
    }

    func cachedArtworkDetail(for _: Track) async -> NowPlayingCachedArtwork? {
        cachedLookups += 1
        return cached
    }

    func extractArtwork(for _: Track) async throws -> MPMediaItemArtwork? {
        extracts += 1
        onExtract?()
        if let extractError { throw extractError }
        return extractResult
    }

    func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        constructed += 1
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    var nowPlayingPlaceholderArtwork: MPMediaItemArtwork { placeholder }
}

/// 小组件替身：取图 / 编码 / 写盘 / 清空全部记录，不碰 UserDefaults 与 WidgetCenter。
@MainActor
final class B4FakeWidget: HomeWidgetSnapshotPublishing {
    var artwork: UIImage?
    var encoded: Data? = Data([0x01, 0x02, 0x03])
    var onArtwork: (@MainActor () -> Void)?

    private(set) var artworkLookups = 0
    private(set) var encodedImages = 0
    private(set) var clearCount = 0
    private(set) var published: [(WidgetTrackData, Data?)] = []

    func artworkImage(for _: Track) async -> UIImage? {
        artworkLookups += 1
        onArtwork?()
        return artwork
    }

    func encodePNG(_: UIImage) async -> Data? {
        encodedImages += 1
        return encoded
    }

    func publish(_ data: WidgetTrackData, artworkData: Data?) async {
        published.append((data, artworkData))
    }

    func clearCurrentTrack() {
        clearCount += 1
    }
}

// MARK: - 装置

@MainActor
private enum B4Art {
    static func image(_ side: CGFloat = 64) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    static func artwork(_ side: CGFloat = 64) -> MPMediaItemArtwork {
        let image = image(side)
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

@MainActor
private func b4Track(_ id: String, hasEmbeddedArt: Bool = false) -> Track {
    Track(stableId: id, title: id, path: "/tmp/\(id).flac", hasEmbeddedArt: hasEmbeddedArt)
}

/// 未注入 Now Playing 出口的引擎：artworkServices 回落生产实现（只做本地文件 IO）。
@MainActor
private func b4ProductionEngine() -> PlayerEngine {
    PlayerEngine(dependencies: PlayerEngineDependencies(
        audioGraph: B2FakeAudioGraph(),
        audioSession: B2FakeAudioSession(),
        telemetry: B2FakeTelemetry(),
        routing: B2FakeRouting()
    ))
}

/// /tmp 下的临时「音频」文件：只用于走文件解析回落链，不参与任何网络/系统媒体中心。
@MainActor
private func b4TempFile(name: String, bytes: Int) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("tingfi-b4-\(UUID().uuidString)-\(name)")
    try Data(repeating: 0x00, count: bytes).write(to: url)
    return url
}

/// 预置歌手名缓存：绕开数据库读取，让发布字段断言只依赖注入层。
@MainActor
private func b4SeedArtist(_ engine: PlayerEngine, track: Track) {
    engine.cachedNowPlayingArtistTrackId = track.stableId
    engine.cachedNowPlayingArtistName = "Artist"
    engine.cachedNowPlayingArtistDirection = ArtistNameNormalizer.direction
}

/// 排到主队列尾部再恢复：保证引擎 DispatchQueue.main.async 的发布已执行（FIFO）。
@MainActor
private func b4DrainMainQueue() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor
private func b4WaitUntil(_ condition: () -> Bool, limit: Int = 500) async {
    for _ in 0 ..< limit {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("条件在 \(limit) 次 yield 后仍未满足")
}

@MainActor
private func b4StartArtworkLoad(_ engine: PlayerEngine, for track: Track) -> Task<Void, Never>? {
    engine.loadArtworkInBackground(for: track)
    return engine.artworkLoadTask
}

@MainActor
struct B4Harness {
    let engine: PlayerEngine
    let center: B4FakeInfoCenter
    let remote: B4FakeRemoteCommands
    let artwork: B4FakeArtwork
    let widget: B4FakeWidget
    let timers: B2FakeTimers
    let telemetry: B2FakeTelemetry

    init() {
        let center = B4FakeInfoCenter()
        let remote = B4FakeRemoteCommands()
        let artwork = B4FakeArtwork(placeholder: B4Art.artwork(512))
        let widget = B4FakeWidget()
        let timers = B2FakeTimers()
        let telemetry = B2FakeTelemetry()
        engine = PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: B2FakeAudioGraph(),
            audioSession: B2FakeAudioSession(),
            telemetry: telemetry,
            routing: B2FakeRouting(),
            decks: B2FakeDecks(),
            timers: timers,
            clock: B2FakeClock(),
            nowPlayingSeams: NowPlayingInjectionSeams(
                infoCenter: center,
                remoteCommands: remote,
                artwork: artwork,
                homeWidget: widget
            )
        ))
        self.center = center
        self.remote = remote
        self.artwork = artwork
        self.widget = widget
        self.timers = timers
        self.telemetry = telemetry
    }

    /// 「当前曲在播、已装好音频文件」的现场。
    @discardableResult
    func primePlayingTrack(_ id: String = "b4-playing") throws -> Track {
        let track = b4Track(id)
        engine.currentTrack = track
        engine.audioFile = try B2AudioFixture.makeFile(frames: 441_000)
        engine.playbackQueue = [track]
        engine.currentIndex = 0
        engine.duration = 100
        engine.playbackTime = 10
        engine.isPlaying = true
        engine.playbackState = .playing
        return track
    }
}

// MARK: - 测试

@MainActor
@Suite(.serialized)
struct PlayerEngineNowPlayingTests {
    // MARK: - 遥控命令

    @Test("遥控装配：首次注册一次，重复调用不再注册")
    func remoteCommandsInstallOnce() {
        let h = B4Harness()

        h.engine.ensureRemoteCommandsSetup()
        h.engine.ensureRemoteCommandsSetup()

        #expect(h.remote.installs.count == 1)
        #expect(h.engine.hasSetupRemoteCommands)
    }

    @Test("遥控暂停：控制中心暂停命令走 pause(fromControlCenter:)")
    func remotePausePausesPlayback() async throws {
        let h = B4Harness()
        try h.primePlayingTrack()
        h.engine.ensureRemoteCommandsSetup()

        await h.remote.handler?.pause()

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
        #expect(h.telemetry.calls.contains("stopTimer"))
    }

    @Test("遥控切换：在播时切到暂停")
    func remoteTogglePausesWhenPlaying() async throws {
        let h = B4Harness()
        try h.primePlayingTrack()
        h.engine.ensureRemoteCommandsSetup()

        await h.remote.handler?.togglePlayPause()

        #expect(h.engine.isPlaying == false)
        #expect(h.engine.playbackState == .paused)
    }

    @Test("遥控切换：暂停时切到播放")
    func remoteToggleStartsPlaybackWhenPaused() async throws {
        let h = B4Harness()
        h.engine.currentTrack = b4Track("b4-toggle")
        h.engine.audioFile = try B2AudioFixture.makeFile(frames: 44_100)
        h.engine.playbackTime = 0
        h.engine.isPlaying = false
        h.engine.playbackState = .paused
        h.engine.ensureRemoteCommandsSetup()

        await h.remote.handler?.togglePlayPause()

        #expect(h.engine.isPlaying)
        #expect(h.engine.playbackState == .playing)
        #expect(h.telemetry.calls.contains("startTimer"))
        #expect(h.telemetry.calls.contains("nowPlaying"))
    }

    // MARK: - 发布

    @Test("发布：完整字典经注入信息中心落盘，playbackState 同步")
    func publishWritesThroughInjectedCenter() async {
        let h = B4Harness()
        let track = b4Track("b4-publish")
        h.engine.currentTrack = track
        h.engine.duration = 245
        h.engine.playbackTime = 12.5
        h.engine.playbackQueue = [track]
        h.engine.currentIndex = 0
        h.engine.isPlaying = true
        h.engine.playbackState = .playing
        b4SeedArtist(h.engine, track: track)
        h.engine.cachedArtwork = B4Art.artwork()
        h.engine.cachedArtworkTrackId = track.stableId

        h.engine.updateNowPlayingInfoEnhanced()
        await b4DrainMainQueue()

        let info = h.center.nowPlayingInfo ?? [:]
        #expect(info[MPMediaItemPropertyTitle] as? String == "b4-publish")
        #expect(info[MPMediaItemPropertyArtist] as? String == "Artist")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval == 245)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 12.5)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 1)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int == 0)
        // 挡的是 2026-11-19 CarPlay 空白：任何一次发布都必须带 artwork 键。
        #expect(info[MPMediaItemPropertyArtwork] != nil)
        #expect(h.center.playbackState == .playing)
        #expect(h.center.infoWrites == 1)
    }

    @Test("发布：无曲目时经注入信息中心清空")
    func publishWithoutTrackClearsInjectedCenter() async {
        let h = B4Harness()
        h.center.nowPlayingInfo = [MPMediaItemPropertyTitle: "上一首"]

        h.engine.updateNowPlayingInfoEnhanced()
        await b4DrainMainQueue()

        #expect(h.center.nowPlayingInfo == nil)
    }

    @Test("进度刷新：只在已有标题的完整字典上改 elapsed / rate")
    func elapsedUpdateKeepsDictionaryComplete() {
        let h = B4Harness()
        h.engine.currentTrack = b4Track("b4-elapsed")
        h.engine.playbackTime = 42
        h.engine.isPlaying = false
        h.center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: "keep",
            MPMediaItemPropertyPlaybackDuration: 100.0,
        ]

        h.engine.updateNowPlayingElapsedTime()

        let info = h.center.nowPlayingInfo ?? [:]
        #expect(info[MPMediaItemPropertyTitle] as? String == "keep")
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval == 42)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0)
        #expect(h.center.playbackState == .paused)
    }

    @Test("进度刷新：无曲目 / 无标题字典都不写（防半份字典刷空白）")
    func elapsedUpdateGuardsMissingTrackAndTitle() {
        let h = B4Harness()
        h.center.nowPlayingInfo = [MPMediaItemPropertyPlaybackDuration: 100.0]
        let baseline = h.center.infoWrites

        h.engine.updateNowPlayingElapsedTime()
        #expect(h.center.infoWrites == baseline)

        h.engine.currentTrack = b4Track("b4-elapsed-guard")
        h.engine.updateNowPlayingElapsedTime()
        #expect(h.center.infoWrites == baseline, "缺标题时不能只写播放进度")
    }

    // MARK: - 封面分支

    @Test("封面：缓存命中直接落缓存并补发（不再解析文件）")
    func artworkCacheHitStoresAndPublishes() async {
        let h = B4Harness()
        let track = b4Track("b4-art-cache")
        h.engine.currentTrack = track
        h.artwork.cached = NowPlayingCachedArtwork(image: B4Art.image(), source: "memory")

        await b4StartArtworkLoad(h.engine, for: track)?.value
        await b4DrainMainQueue()

        #expect(h.artwork.cachedLookups == 1)
        #expect(h.artwork.extracts == 0)
        #expect(h.artwork.constructed == 1)
        #expect(h.engine.cachedArtworkTrackId == track.stableId)
        #expect(h.engine.cachedArtwork != nil)
        #expect(h.center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == track.title)
    }

    @Test("封面：本曲无内嵌封面只标记已处理，不解析文件")
    func artworkWithoutEmbeddedArtMarksProcessed() async {
        let h = B4Harness()
        let track = b4Track("b4-art-none")
        h.engine.currentTrack = track

        await b4StartArtworkLoad(h.engine, for: track)?.value

        #expect(h.artwork.extracts == 0)
        #expect(h.engine.cachedArtworkTrackId == track.stableId)
        #expect(h.engine.cachedArtwork == nil)
        #expect(h.center.infoWrites == 0)
    }

    @Test("封面：解析成功落缓存并补发")
    func artworkExtractionStoresAndPublishes() async {
        let h = B4Harness()
        let track = b4Track("b4-art-ok", hasEmbeddedArt: true)
        h.engine.currentTrack = track
        h.artwork.extractResult = B4Art.artwork()

        await b4StartArtworkLoad(h.engine, for: track)?.value
        await b4DrainMainQueue()

        #expect(h.artwork.extracts == 1)
        #expect(h.engine.cachedArtwork != nil)
        #expect(h.engine.cachedArtworkTrackId == track.stableId)
        #expect(h.engine.artworkRetryTrackId == nil)
        #expect(h.center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == track.title)
    }

    @Test("封面：解析不出图时标记回前台重试，不钉成无封面")
    func artworkExtractionFailureMarksRetry() async {
        let h = B4Harness()
        let track = b4Track("b4-art-fail", hasEmbeddedArt: true)
        h.engine.currentTrack = track

        await b4StartArtworkLoad(h.engine, for: track)?.value

        #expect(h.artwork.extracts == 1)
        #expect(h.engine.artworkRetryTrackId == track.stableId)
        #expect(h.engine.cachedArtwork == nil)
    }

    @Test("封面：解析抛错同样标记重试，不上抛")
    func artworkExtractionErrorMarksRetry() async {
        let h = B4Harness()
        let track = b4Track("b4-art-throw", hasEmbeddedArt: true)
        h.engine.currentTrack = track
        h.artwork.extractError = B4TestError.injected

        await b4StartArtworkLoad(h.engine, for: track)?.value

        #expect(h.engine.artworkRetryTrackId == track.stableId)
        #expect(h.engine.cachedArtwork == nil)
    }

    @Test("封面：解析期间切歌 → 旧代际结果丢弃")
    func artworkResultDroppedAfterTrackChange() async {
        let h = B4Harness()
        let track = b4Track("b4-art-stale", hasEmbeddedArt: true)
        h.engine.currentTrack = track
        h.artwork.extractResult = B4Art.artwork()
        h.artwork.onExtract = { @MainActor in
            h.engine.resetNowPlayingCachesForTrackChange()
        }

        await b4StartArtworkLoad(h.engine, for: track)?.value

        #expect(h.engine.cachedArtwork == nil)
        #expect(h.engine.cachedArtworkTrackId == nil)
    }

    @Test("回前台补封面：只对标记过的曲目重试一次")
    func retryArtworkOnlyForMarkedTrack() async {
        let h = B4Harness()
        let track = b4Track("b4-art-retry", hasEmbeddedArt: true)
        h.engine.currentTrack = track
        h.engine.artworkRetryTrackId = track.stableId
        h.artwork.extractResult = B4Art.artwork()

        h.engine.retryArtworkIfNeeded()
        await h.engine.artworkLoadTask?.value

        #expect(h.artwork.extracts == 1)
        #expect(h.engine.artworkRetryTrackId == nil)
    }

    @Test("回前台补封面：没有重试标记时什么都不做")
    func retryArtworkSkippedWithoutMarker() {
        let h = B4Harness()
        h.engine.currentTrack = b4Track("b4-art-noretry", hasEmbeddedArt: true)

        h.engine.retryArtworkIfNeeded()

        #expect(h.engine.artworkLoadTask == nil)
        #expect(h.artwork.extracts == 0)
    }

    @Test("封面解析：同曲单飞，换曲替换任务")
    func artworkLoadIsSingleFlightPerTrack() {
        let h = B4Harness()
        let first = b4Track("b4-art-a", hasEmbeddedArt: true)
        let second = b4Track("b4-art-b", hasEmbeddedArt: true)

        h.engine.loadArtworkInBackground(for: first)
        h.engine.loadArtworkInBackground(for: first)
        #expect(h.engine.artworkLoadTaskTrackId == first.stableId)

        h.engine.loadArtworkInBackground(for: second)
        #expect(h.engine.artworkLoadTaskTrackId == second.stableId)
    }

    // MARK: - 定时器

    @Test("定时器：经注入工厂以 0.25s 起停，不碰真实 Timer")
    func playbackTimerUsesInjectedScheduler() {
        let h = B4Harness()

        h.engine.startPlaybackTimer()
        #expect(h.timers.intervals == [0.25])
        #expect(h.engine.playbackTimer != nil)

        h.engine.stopPlaybackTimer()
        #expect(h.engine.playbackTimer == nil)
    }

    @Test("回前台：在播则重启定时器并补一次封面")
    func resumeRestartsTimerAndRetriesArtwork() async {
        let h = B4Harness()
        let track = b4Track("b4-resume", hasEmbeddedArt: true)
        h.engine.currentTrack = track
        h.engine.isPlaying = true
        h.engine.artworkRetryTrackId = track.stableId
        h.artwork.extractResult = B4Art.artwork()

        h.engine.suspendUITimersForBackground()
        h.engine.resumeUITimersForForeground()

        #expect(h.engine.isInBackground == false)
        #expect(h.timers.intervals == [0.25])

        await h.engine.artworkLoadTask?.value
        #expect(h.artwork.extracts == 1)
    }

    // MARK: - 小组件

    @Test("小组件：无曲目清空快照")
    func widgetClearsWithoutTrack() {
        let h = B4Harness()

        h.engine.updateWidgetData()

        #expect(h.widget.clearCount == 1)
        #expect(h.widget.published.isEmpty)
    }

    @Test("小组件：有曲目写快照 + 刷新时间线")
    func widgetPublishesSnapshot() async {
        let h = B4Harness()
        let track = b4Track("b4-widget")
        h.engine.currentTrack = track
        h.engine.duration = 245
        h.engine.playbackTime = 12
        h.engine.isPlaying = true
        h.widget.artwork = B4Art.image()

        h.engine.updateWidgetData()
        await b4WaitUntil { h.widget.published.count == 1 }

        #expect(h.widget.encodedImages == 1)
        let published = h.widget.published[0]
        #expect(published.0.trackId == track.stableId)
        #expect(published.0.title == track.displayTitle)
        #expect(published.0.isPlaying)
        #expect(published.0.durationSeconds == 245)
        #expect(published.0.elapsedSeconds == 12)
        #expect(published.1 == h.widget.encoded)
    }

    @Test("小组件：无封面时仍写快照（artworkData = nil）")
    func widgetPublishesWithoutArtwork() async {
        let h = B4Harness()
        h.engine.currentTrack = b4Track("b4-widget-plain")

        h.engine.updateWidgetData()
        await b4WaitUntil { h.widget.published.count == 1 }

        #expect(h.widget.encodedImages == 0)
        #expect(h.widget.published[0].1 == nil)
    }

    @Test("小组件：等待封面期间切歌 → 丢弃旧曲快照")
    func widgetDropsStaleTrack() async {
        let h = B4Harness()
        h.engine.currentTrack = b4Track("b4-widget-old")
        h.widget.artwork = B4Art.image()
        h.widget.onArtwork = { @MainActor in
            h.engine.currentTrack = b4Track("b4-widget-new")
        }

        h.engine.updateWidgetData()
        await b4WaitUntil { h.widget.artworkLookups == 1 }
        await b4DrainMainQueue()

        #expect(h.widget.published.isEmpty)
    }

    // MARK: - 语言热切换 / 状态恢复（updateWidgetData 语义点）

    @Test("语言热切换：清歌手缓存后重发 Now Playing 并刷新小组件快照")
    func languageChangeRefreshesNowPlayingAndWidget() async {
        let h = B4Harness()
        let track = b4Track("b4-lang-\(UUID().uuidString)")
        h.engine.currentTrack = track
        h.engine.duration = 200
        h.engine.playbackTime = 9
        h.engine.playbackQueue = [track]
        h.engine.currentIndex = 0
        h.engine.isPlaying = true
        h.engine.playbackState = .playing
        b4SeedArtist(h.engine, track: track)
        h.engine.cachedArtwork = B4Art.artwork()
        h.engine.cachedArtworkTrackId = track.stableId
        h.widget.artwork = B4Art.image()

        h.engine.handleLanguageDidChange()
        await b4WaitUntil { h.widget.published.count == 1 }
        await b4DrainMainQueue()

        #expect(h.engine.cachedNowPlayingArtistTrackId == track.stableId)
        #expect(h.engine.cachedNowPlayingArtistName == nil, "旧语言缓存的歌手名必须作废")
        #expect(h.center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == track.displayTitle)
        #expect(h.widget.published.first?.0.trackId == track.stableId)
    }

    @Test("状态恢复：TingFiState 命中后恢复 UI 并刷新小组件快照")
    func restoreUIStatePublishesWidgetSnapshot() async throws {
        let h = B4Harness()
        let defaults = UserDefaults.standard
        let previousState = defaults.dictionary(forKey: "TingFiState")
        let stableId = "b4-restore-\(UUID().uuidString)"
        let track = Track(
            stableId: stableId,
            title: "恢复曲",
            durationMs: 120_000,
            path: "/tmp/\(stableId).flac"
        )
        try DatabaseManager.shared.upsertTrack(track)
        defaults.set([
            "currentTrackStableId": stableId,
            "playbackTime": 42.0,
            "queueTrackIds": [String](),
            "originalQueueTrackIds": [String](),
            "currentIndex": 0,
            "isRepeating": false,
            "isShuffled": false,
            "isLoopingSong": false,
            "lastSavedAt": Date(),
        ] as [String: Any], forKey: "TingFiState")
        defer {
            if let previousState {
                defaults.set(previousState, forKey: "TingFiState")
            } else {
                defaults.removeObject(forKey: "TingFiState")
            }
            try? DatabaseManager.shared.deleteTrack(byStableId: stableId)
        }
        h.widget.artwork = B4Art.image()

        await h.engine.restoreUIStateOnly()
        await b4WaitUntil { h.widget.published.count == 1 }

        #expect(h.engine.currentTrack?.stableId == stableId)
        #expect(h.engine.playbackQueue.map(\.stableId) == [stableId])
        #expect(h.engine.currentIndex == 0)
        #expect(h.engine.playbackTime == 42)
        #expect(h.engine.duration == 120)
        #expect(h.engine.playbackState == .stopped)
        #expect(!h.engine.isPlaying)
        #expect(h.widget.published.first?.0.trackId == stableId)
    }

    // MARK: - 生产实现（真文件解析 / 构造）

    @Test("生产封面解析：普通音频文件（.wav）无内嵌封面 → nil")
    func productionExtractionWalksAVAsset() async throws {
        let url = try b4TempFile(name: "plain.wav", bytes: 4096)
        let engine = b4ProductionEngine()
        let track = Track(stableId: "b4-prod-wav", title: "wav", path: url.path, hasEmbeddedArt: true)

        let artwork = try await engine.artworkServices.extractArtwork(for: track)

        #expect(artwork == nil)
    }

    @Test("生产封面解析：垃圾 FLAC / DSF 走解析回落链并安全返回 nil")
    func productionExtractionFallsBackSafely() async throws {
        let engine = b4ProductionEngine()

        let flac = try b4TempFile(name: "junk.flac", bytes: 2048)
        let flacTrack = Track(stableId: "b4-prod-flac", title: "flac", path: flac.path, hasEmbeddedArt: true)
        let flacArtwork = try await engine.artworkServices.extractArtwork(for: flacTrack)
        #expect(flacArtwork == nil)

        let dsf = try b4TempFile(name: "junk.dsf", bytes: 2048)
        let dsfTrack = Track(stableId: "b4-prod-dsf", title: "dsf", path: dsf.path, hasEmbeddedArt: true)
        let dsfArtwork = try await engine.artworkServices.extractArtwork(for: dsfTrack)
        #expect(dsfArtwork == nil)
    }

    @Test("生产封面构造：真图尺寸如实带回，占位图恒为 512")
    func productionArtworkConstruction() {
        let engine = b4ProductionEngine()

        let artwork = engine.artworkServices.makeArtwork(from: B4Art.image(200))
        #expect(PlayerEngine.artworkSide(artwork) == 200)
        #expect(PlayerEngine.artworkSide(engine.artworkServices.nowPlayingPlaceholderArtwork) == 512)
    }

    @Test("生产封面缓存探测：文件不存在 → nil（不抛错）")
    func productionCacheProbeReturnsNilWhenMissing() async {
        let engine = b4ProductionEngine()
        let track = Track(
            stableId: "b4-prod-cache-miss",
            title: "cache",
            path: "/tmp/tingfi-b4-does-not-exist-\(UUID().uuidString).flac",
            hasEmbeddedArt: true
        )

        let detail = await engine.artworkServices.cachedArtworkDetail(for: track)

        #expect(detail == nil)
    }

    @Test("生产小组件编码：PNG 编码产出非空数据")
    func productionWidgetEncodingProducesPNG() async {
        let data = await SystemHomeWidgetSnapshotPublisher.shared.encodePNG(B4Art.image(32))

        #expect(data != nil)
        #expect(data?.isEmpty == false)
    }
}
