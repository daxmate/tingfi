//
//  PlayerEngineQueueTests.swift
//  TingFiTests
//
//  S2：PlayerEngine+Queue 编排层（play / next / previous / jump / 删改 / 恢复）的回归。
//
//  为什么需要：S1 把队列的「决策」抽成了纯函数（PlaybackQueuePlansTests 已锁），但
//  playTrack / nextTrack / previousTrack / jumpToQueueIndex / applyQueueRemoval /
//  restoreOriginalQueue 这些**编排**仍直接调载入、起播、seek、交叉淡化、落盘、DB，
//  单测跑不到（S1 推送后 CI diff 覆盖率 6/54 就是死在这里）。
//
//  做法：`PlaybackQueueServing` 注入缝 + 记录调用顺序 / 次数的替身（`queueSeam`），
//  断言「出口顺序 + 引擎状态」，不断言内部实现细节。生产路径 = seam 为 nil 时落回
//  引擎自身（conformance 零胶水），行为零变化。
//
//  为什么每个用例 new 一个 PlayerEngine 而不是用 .shared：Swift Testing 的 `.serialized`
//  只串行化**同一 suite**，别的 suite（ShuffleOrderModeTests 等）仍会并行读写 .shared；
//  注入缝是实例状态，共用单例会让「本 suite 装了替身」泄漏到并行 suite（实测：
//  ShuffleOrderModeTests 的 insertNext 作废断言因此变红）。`init(dependencies:)` 是
//  既有的测试构造入口（PlayerEngineTransportTests 同款），实例彼此隔离。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

/// 队列编排出口替身：按顺序记录调用，返回值/错误可注入。
@MainActor
private final class RecordingQueueSeam: PlaybackQueueServing {
    enum Call: Equatable {
        case ensureRestored
        case load(String)
        case play
        case seek(Double)
        case crossfade(Int)
        case cancelCompletions
        case stopDecks
        case invalidatePreload
        case saveState
        case restoreDB([String])
    }

    private(set) var calls: [Call] = []
    var loadResult = true
    var crossfadeResult = false
    var restoredTracks: [Track] = []
    var restoreError: (any Error)?

    func ensurePlayerStateRestored() async { calls.append(.ensureRestored) }

    func loadTrack(_ track: Track, preservePlaybackTime: Bool) async -> Bool {
        calls.append(.load(track.stableId))
        return loadResult
    }

    func play() { calls.append(.play) }

    func seek(to time: Double) async { calls.append(.seek(time)) }

    func attemptManualCrossfade(targetIndex: Int) async -> Bool {
        calls.append(.crossfade(targetIndex))
        return crossfadeResult
    }

    func cancelPendingCompletions() { calls.append(.cancelCompletions) }

    func stopAllCrossfadeDecks() { calls.append(.stopDecks) }

    func invalidatePreloadedNextAfterQueueChange() { calls.append(.invalidatePreload) }

    func savePlayerState() { calls.append(.saveState) }

    func tracksByStableIds(_ ids: [String]) throws -> [Track] {
        calls.append(.restoreDB(ids))
        if let restoreError { throw restoreError }
        return restoredTracks
    }
}

private struct QueueSeamTestError: Error {}

/// 队列用例只驱动编排，不进真实音频路径；这里给 `init(dependencies:)` 提供全部空实现
/// （play() 已被 seam 拦下，这些出口不会被执行）。
@MainActor
private final class QueueTestDependencies: PlaybackAudioGraphControlling,
    PlaybackAudioSessionControlling, PlaybackTelemetryPublishing, PlaybackRoutingControlling {
    var isAudioEngineRunning = false
    var isColdStartPlayPending = false

    func ensureAudioEngineSetup(with _: AVAudioFormat?) {}
    func startAudioEngine() throws {}
    func stopAllCrossfadeDecks() {}
    func scheduleSegment(
        from _: AVAudioFramePosition,
        file _: AVAudioFile,
        track _: Track?,
        trackIndex _: Int?
    ) -> Bool { true }
    func playActivePlayerNode() {}

    func ensureAudioSessionSetup() {}
    func activateAudioSession() throws {}

    func nowPlayingElapsedTime() -> TimeInterval { 0 }
    func startPlaybackTimer() {}
    func stopPlaybackTimer() {}
    func recordPlaybackBegan(track _: Track?, at _: TimeInterval) {}
    func updateNowPlayingInfoEnhanced() {}
    func updateWidgetData() {}
    func startBackgroundMonitoring() {}
    func endBackgroundMonitoring() {}
    func stopSilentPlaybackForPause() {}
    func preloadAndScheduleNextIfNeeded() {}
    func ensureAudioSessionNotificationsSetup() {}
    func ensureRemoteCommandsSetup() {}

    func ensureColdStartPlayback(reason _: String) {}
    func restorePlaybackStateIfNeeded(reason _: String) async -> Bool { false }
    func playViaSFB() throws {}
    func playDecoded() {}
    func reloadCurrentTrackThenReplay() {}
}

@MainActor
@Suite(.serialized)
struct PlayerEngineQueueTests {
    private func makeTrack(_ id: String) -> Track {
        Track(stableId: id, title: id, path: "/tmp/tingfi-queue-\(id).flac")
    }

    /// 独立实例（不碰 .shared）：注入缝是实例状态，避免与并行 suite 抢单例。
    private func makeEngine() -> PlayerEngine {
        let deps = QueueTestDependencies()
        return PlayerEngine(dependencies: PlayerEngineDependencies(
            audioGraph: deps,
            audioSession: deps,
            telemetry: deps,
            routing: deps
        ))
    }

    /// 每个用例的固定现场。
    private func stage(
        _ engine: PlayerEngine,
        queue: [Track],
        index: Int = 0,
        track: Track? = nil,
        shuffled: Bool = false,
        playing: Bool = false,
        sfb: Bool = false,
        time: Double = 0
    ) {
        engine.playbackQueue = queue
        engine.currentIndex = index
        engine.currentTrack = track ?? queue[safe: index]
        engine.originalQueue = []
        engine.isShuffled = shuffled
        engine.isRepeating = false
        engine.isLoopingSong = false
        engine.isPlaying = playing
        engine.playbackState = .paused
        engine.playbackTime = time
        engine.usingSFBEngine = sfb
        engine.nextTrack = nil
        engine.nextTrackIndex = nil
        engine.gaplessScheduled = false
    }

    // MARK: - 1. playTrack：队列替换 / 点播定位 / 随机锚点

    @Test("playTrack：空队列 → 队列替换成单曲，索引落在点播曲")
    func playTrackEmptyQueue() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        stage(engine, queue: [], index: 0, track: nil)

        let solo = makeTrack("solo")
        await engine.playTrack(solo, queue: [])

        #expect(engine.playbackQueue.map(\.stableId) == ["solo"])
        #expect(engine.currentIndex == 0)
        #expect(engine.currentTrack?.stableId == "solo")
        #expect(seam.calls == [.ensureRestored, .load("solo"), .play])
    }

    @Test("playTrack：传入队列 → 保留队列，索引落在点播曲")
    func playTrackLandsOnTappedTrack() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        stage(engine, queue: [], index: 0, track: nil)

        await engine.playTrack(b, queue: [a, b, c])

        #expect(engine.playbackQueue.map(\.stableId) == ["a", "b", "c"])
        #expect(engine.currentIndex == 1)
        #expect(engine.currentTrack?.stableId == "b")
        #expect(seam.calls == [.ensureRestored, .load("b"), .play])
    }

    @Test("playTrack：随机开启 → 点播曲仍是播放锚点（index 0）")
    func playTrackShuffledAnchorsTappedTrack() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        stage(engine, queue: [], index: 0, track: nil, shuffled: true)

        await engine.playTrack(b, queue: [a, b, c])

        #expect(engine.playbackQueue.count == 3)
        #expect(engine.playbackQueue.first?.stableId == "b")
        #expect(engine.currentIndex == 0)
        #expect(engine.currentTrack?.stableId == "b")
        #expect(engine.originalQueue == ["a", "b", "c"])
        #expect(seam.calls == [.ensureRestored, .load("b"), .play])
    }

    /// CUE 虚拟曲目：三行 track 共享同一整轨文件（path 相同）、album_id 为 NULL
    /// （真机库里 cue 专辑曾被孤儿清理删掉，album_id 就是 NULL）。
    /// 点播必须按 stableId 定位到点中的那一首并进入载入——不得因同 path 被当成
    /// 「已在播的同一首」或因为 album_id 为空而提前 return。
    /// 三行同 path 的 cue 虚拟曲目（album_id 均 NULL）。
    private func makeCueTracks() -> [Track] {
        let path = "/tmp/tingfi-cue/whole.flac"
        let cuePath = "/tmp/tingfi-cue/album.cue"
        return (1 ... 3).map { number in
            Track(
                stableId: "cue-\(number)",
                albumId: nil,
                artistId: nil,
                title: "Cue Track \(number)",
                trackNo: number,
                path: path,
                cueSourcePath: cuePath,
                cueTrackNo: number,
                startOffset: Double(number - 1) * 237,
                endOffset: number == 3 ? nil : Double(number) * 237
            )
        }
    }

    @Test("playTrack：CUE 虚拟曲目（同 path 三行 + album_id NULL）照常载入点中那一首")
    func playTrackCueVirtualTrackEntersLoad() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let tracks = makeCueTracks()
        stage(engine, queue: [], index: 0, track: nil)

        await engine.playTrack(tracks[1], queue: tracks)

        #expect(engine.playbackQueue.map(\.stableId) == ["cue-1", "cue-2", "cue-3"])
        #expect(engine.currentIndex == 1)
        #expect(engine.currentTrack?.stableId == "cue-2")
        #expect(seam.calls == [.ensureRestored, .load("cue-2"), .play])
    }

    @Test("playTrack：CUE 虚拟曲目 + 随机开启 → 锚点仍是点中的那首，且照常 load + play")
    func playTrackCueVirtualTrackWithShuffleStarts() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let tracks = makeCueTracks()
        stage(engine, queue: [], index: 0, track: nil, shuffled: true)

        await engine.playTrack(tracks[1], queue: tracks)

        // 随机把「点中的那首」搬到 index 0 作锚点，队列成员一个不少（同 path 不合并）。
        #expect(engine.playbackQueue.count == 3)
        #expect(engine.playbackQueue.first?.stableId == "cue-2")
        #expect(Set(engine.playbackQueue.map(\.stableId)) == ["cue-1", "cue-2", "cue-3"])
        #expect(engine.currentIndex == 0)
        #expect(engine.currentTrack?.stableId == "cue-2")
        #expect(seam.calls == [.ensureRestored, .load("cue-2"), .play])
    }

    @Test("playTrack + SFB 仍在播：resumeSFB 分支只恢复播放态")
    func playTrackSFBResumesWithoutPlayCall() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        defer { engine.stopPlaybackTimer() }
        let t = makeTrack("t")
        stage(engine, queue: [], index: 0, track: nil, playing: true, sfb: true)

        await engine.playTrack(t, queue: [])

        #expect(seam.calls == [.ensureRestored, .load("t")])
        #expect(engine.playbackState == .playing)
    }

    @Test("playTrack：载入失败 → 不起播（guard 早退）")
    func playTrackLoadFailureDoesNotPlay() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        seam.loadResult = false
        engine.queueSeam = seam
        let t = makeTrack("t")
        stage(engine, queue: [], index: 0, track: nil)

        await engine.playTrack(t, queue: [])

        #expect(seam.calls == [.ensureRestored, .load("t")])
    }

    // MARK: - 2. 空队列 / 单曲队列：no-op 与回开头

    @Test("空队列：next / previous 都不换曲、不碰任何出口")
    func emptyQueueNextPreviousAreNoOps() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        stage(engine, queue: [], index: 0, track: nil)

        await engine.nextTrack()
        await engine.previousTrack()

        #expect(seam.calls.isEmpty)
        #expect(engine.playbackQueue.isEmpty)
    }

    @Test("单曲队列 next 播放中：只 seek(0)，不载入不换曲，继续播放")
    func singleItemNextSeeksToZeroWhilePlaying() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        stage(engine, queue: [a], index: 0, track: a, playing: true, time: 5)
        engine.playbackState = .playing

        await engine.nextTrack()

        #expect(seam.calls == [.seek(0)])
        #expect(engine.playbackQueue.map(\.stableId) == ["a"])
        #expect(engine.currentIndex == 0)
        #expect(engine.currentTrack?.stableId == "a")
        #expect(engine.isPlaying)
        #expect(engine.playbackState == .playing)
    }

    @Test("单曲队列 previous 暂停中且已播 >3s：仍只 seek(0)，保持暂停且不自动起播")
    func singleItemPreviousSeeksToZeroWhilePaused() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        stage(engine, queue: [a], index: 0, track: a, playing: false, time: 5)

        await engine.previousTrack()

        #expect(seam.calls == [.seek(0)])
        #expect(engine.playbackQueue.map(\.stableId) == ["a"])
        #expect(engine.currentIndex == 0)
        #expect(engine.currentTrack?.stableId == "a")
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
    }

    // MARK: - 3. previous > 3s：只 seek，不换曲

    @Test("previous >3s：只 seek(0) 一次，不换曲、不载入")
    func previousAfterThreeSecondsOnlySeeks() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 1, track: b, playing: true, time: 5)

        await engine.previousTrack(autoplay: true)

        #expect(seam.calls == [.seek(0)])
        #expect(engine.currentIndex == 1)
        #expect(engine.currentTrack?.stableId == "b")
    }

    // MARK: - 4. autoplay = false：载入但不起播，走暂停块

    @Test("next autoplay=false：仍载入下一首，但不 play，走暂停块（异步）")
    func nextWithoutAutoplayLoadsThenPauses() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 0, track: a, playing: true)

        await engine.nextTrack(autoplay: false)
        // 暂停块在 DispatchQueue.main.async 里执行：让出主线程一次再断言。
        try? await Task.sleep(for: .milliseconds(100))

        #expect(seam.calls == [.load("b"), .cancelCompletions, .stopDecks])
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.currentIndex == 1)
        // currentTrack 由真实 loadTrack 落定；替身只记录载入目标（生产语义未变）。
        #expect(seam.calls.contains(.load("b")))
    }

    @Test("previous autoplay=false：载入上一首后在 MainActor 块里置暂停")
    func previousWithoutAutoplayLoadsThenPauses() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 1, track: b, time: 1)

        await engine.previousTrack(autoplay: false)

        #expect(seam.calls == [.load("a"), .cancelCompletions, .stopDecks])
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.currentIndex == 0)
        #expect(engine.playbackTime == 0)
    }

    @Test("previous >3s 且非自动播：只 seek，并把播放态落成暂停")
    func previousAfterThreeSecondsWhilePausedMarksPaused() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 1, track: b, time: 5)

        await engine.previousTrack(autoplay: false)

        #expect(seam.calls == [.seek(0)])
        #expect(!engine.isPlaying)
        #expect(engine.playbackState == .paused)
        #expect(engine.currentIndex == 1)
    }

    // MARK: - 5. 插播 / 删除后的预载作废

    @Test("insertNext：插入点 = 当前曲之后，且预载作废恰好一次")
    func insertNextInvalidatesPreloadOnce() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 0, track: a)
        engine.gaplessScheduled = true

        engine.insertNext(makeTrack("c"))

        #expect(engine.playbackQueue.map(\.stableId) == ["a", "c", "b"])
        #expect(seam.calls == [.invalidatePreload])
    }

    @Test("addToQueue：追加队尾并作废预载一次")
    func addToQueueInvalidatesPreloadOnce() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        stage(engine, queue: [a], index: 0, track: a)

        engine.addToQueue(makeTrack("z"))

        #expect(engine.playbackQueue.map(\.stableId) == ["a", "z"])
        #expect(seam.calls == [.invalidatePreload])
    }

    @Test("moveQueueItems：重排后保存一次状态")
    func moveQueueItemsSavesState() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        stage(engine, queue: [a, b, c], index: 0, track: a)

        engine.moveQueueItems(from: IndexSet(integer: 0), to: 2)

        #expect(engine.playbackQueue.map(\.stableId) == ["b", "a", "c"])
        #expect(engine.currentIndex == 1)
        #expect(seam.calls == [.invalidatePreload, .saveState])
    }

    // MARK: - 6/7. 删除：当前项 / 队列外 id 都是 no-op

    @Test("删除当前项：no-op（队列不变、不保存）")
    func removingCurrentItemIsNoOp() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 0, track: a)

        engine.removeQueueItems(at: IndexSet(integer: 0))
        engine.removeQueueItem(stableId: "a")

        #expect(seam.calls.isEmpty)
        #expect(engine.playbackQueue.map(\.stableId) == ["a", "b"])
        #expect(engine.currentIndex == 0)
    }

    @Test("队列外来 id 删除：no-op")
    func removingUnknownIdIsNoOp() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        stage(engine, queue: [a], index: 0, track: a)

        engine.removeQueueItem(stableId: "not-in-queue")

        #expect(seam.calls.isEmpty)
        #expect(engine.playbackQueue.map(\.stableId) == ["a"])
    }

    @Test("删除非当前项：移除 + 作废预载 + 保存")
    func removingOtherItemApplies() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        stage(engine, queue: [a, b, c], index: 0, track: a)

        engine.removeQueueItem(stableId: "c")

        #expect(engine.playbackQueue.map(\.stableId) == ["a", "b"])
        #expect(engine.currentIndex == 0)
        #expect(seam.calls == [.invalidatePreload, .saveState])
    }

    // MARK: - 8. restoreOriginalQueue：差集补尾 + 定位 / DB 抛错

    @Test("关随机恢复原队列：差集补尾 + 当前曲定位")
    func restoreOriginalQueueMergesAdditionsAndLocatesCurrent() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        let d = makeTrack("d")
        // 随机期间：队列被打乱成 [c, a, d]（d 是随机期间新增），正在播 d。
        stage(engine, queue: [c, a, d], index: 2, track: d, shuffled: true)
        engine.originalQueue = ["a", "b", "c"]
        seam.restoredTracks = [a, b, c]

        engine.toggleShuffle() // 关随机 → restoreOriginalQueue

        #expect(engine.playbackQueue.map(\.stableId) == ["a", "b", "c", "d"])
        #expect(engine.currentIndex == 3)
        #expect(engine.currentTrack?.stableId == "d")
        #expect(!engine.isShuffled)
        #expect(seam.calls == [.restoreDB(["a", "b", "c"]), .invalidatePreload])
    }

    @Test("恢复原队列：当前曲不在合并队列 → 索引夹紧")
    func restoreOriginalQueueClampsIndexWhenCurrentMissing() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let gone = makeTrack("gone")
        stage(engine, queue: [gone], index: 0, track: gone, shuffled: true)
        engine.originalQueue = ["a", "b"]
        seam.restoredTracks = [a, b]

        engine.toggleShuffle()

        #expect(engine.playbackQueue.map(\.stableId) == ["a", "b", "gone"])
        #expect(engine.currentIndex == 2)
    }

    @Test("恢复原队列：DB 抛错 → 队列与当前曲不动")
    func restoreOriginalQueueSurvivesDatabaseError() {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        seam.restoreError = QueueSeamTestError()
        engine.queueSeam = seam
        let c = makeTrack("c")
        let a = makeTrack("a")
        stage(engine, queue: [c, a], index: 1, track: a, shuffled: true)
        engine.originalQueue = ["a", "c"]

        engine.toggleShuffle()

        #expect(engine.playbackQueue.map(\.stableId) == ["c", "a"])
        #expect(engine.currentIndex == 1)
        #expect(engine.currentTrack?.stableId == "a")
        #expect(seam.calls == [.restoreDB(["a", "c"]), .invalidatePreload])
    }

    // MARK: - 9. jumpToQueueIndex：越界 guard / 正常跳转

    @Test("jumpToQueueIndex 越界：无任何副作用")
    func jumpOutOfRangeIsNoOp() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        stage(engine, queue: [a], index: 0, track: a)

        await engine.jumpToQueueIndex(5)
        await engine.jumpToQueueIndex(-1)

        #expect(seam.calls.isEmpty)
        #expect(engine.currentIndex == 0)
        #expect(engine.playbackQueue.map(\.stableId) == ["a"])
    }

    @Test("jumpToQueueIndex：载入 + 起播 + 保存")
    func jumpToQueueIndexLoadsAndSaves() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        stage(engine, queue: [a, b, c], index: 0, track: a)

        await engine.jumpToQueueIndex(2)

        #expect(seam.calls == [.load("c"), .play, .saveState])
        #expect(engine.currentIndex == 2)
    }

    @Test("jumpToQueueIndex + SFB 且仍在播：只恢复播放态，不调 play()")
    func jumpToQueueIndexSFBResumesWithoutPlayCall() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        defer { engine.stopPlaybackTimer() }
        let a = makeTrack("a")
        let b = makeTrack("b")
        let c = makeTrack("c")
        stage(engine, queue: [a, b, c], index: 0, track: a, playing: true, sfb: true)

        await engine.jumpToQueueIndex(2)

        #expect(seam.calls == [.load("c"), .saveState])
        #expect(engine.currentIndex == 2)
        #expect(engine.playbackState == .playing)
    }

    // MARK: - 交叉淡化 / 起播分支（next / previous）

    @Test("next 自动播且淡化成功：直接交淡化，不再载入")
    func nextCrossfadeSuccessShortCircuits() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        seam.crossfadeResult = true
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 0, track: a, playing: true)

        await engine.nextTrack()

        #expect(seam.calls == [.crossfade(1)])
        #expect(engine.currentIndex == 0)
    }

    @Test("next 自动播、淡化不可用：环形载入下一首并 play")
    func nextWithoutCrossfadeLoadsAndPlays() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 1, track: b, playing: true)

        await engine.nextTrack()

        #expect(seam.calls == [.crossfade(0), .load("a"), .play])
        #expect(engine.currentIndex == 0)
    }

    @Test("next + SFB 且仍在播：resumeSFB 只恢复播放态，不调 play()")
    func nextSFBResumesWithoutPlayCall() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        defer { engine.stopPlaybackTimer() }
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 0, track: a, playing: true, sfb: true)

        await engine.nextTrack()

        #expect(seam.calls == [.crossfade(1), .load("b")])
        #expect(engine.currentIndex == 1)
        #expect(engine.playbackState == .playing)
    }

    @Test("previous <3s 自动播：淡化 → 载入上一首 → MainActor 内 play")
    func previousLoadsAndPlaysInsideMainActorBlock() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 1, track: b, playing: true, time: 1)

        await engine.previousTrack(autoplay: true)

        #expect(seam.calls == [.crossfade(0), .load("a"), .play])
        #expect(engine.currentIndex == 0)
    }

    @Test("previous <3s + SFB 且仍在播：resumeSFB 只恢复播放态")
    func previousSFBResumesWithoutPlayCall() async {
        let engine = makeEngine()
        let seam = RecordingQueueSeam()
        engine.queueSeam = seam
        defer { engine.stopPlaybackTimer() }
        let a = makeTrack("a")
        let b = makeTrack("b")
        stage(engine, queue: [a, b], index: 1, track: b, playing: true, sfb: true, time: 1)

        await engine.previousTrack(autoplay: true)

        #expect(seam.calls == [.crossfade(0), .load("a")])
        #expect(engine.playbackState == .playing)
        #expect(engine.currentIndex == 0)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
