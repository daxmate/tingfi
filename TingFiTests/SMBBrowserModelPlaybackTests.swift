//
//  SMBBrowserModelPlaybackTests.swift
//  TingFiTests
//
//  SMB-5 浏览页队列 / 后台预取 / 取消 / 失败路径的注入式单测（2026-12-22）。
//
//  为什么：SMBBrowserModel 此前直连 SMBClient（真实 NAS / Keychain），CI diff 覆盖率 0/121。
//  做法：仅加最小协议缝 SMBBrowserClient（SMBTrackLocator.swift，SMBClient 生产实现不变）
//  与 init(client:) 测试注入；下载/落盘/队列/预取全部复用既有唯一实现
//  （SMBCacheDownload / WebDAVCacheStore / SMBBrowserQueue / SMBIdentity）。
//  用例覆盖：缓存命中播放、未缓存播放、后台预取、open/goUp/cancelPlayback 取消预取、
//  下载失败行错误、playNext 命中/下载/失败/取消。
//  自证：若把 play 里的 queue 改回 [track]，队列断言会红；若去掉 prefetchRemaining 调用，
//  「预取落盘」断言会红。
//
//  target: ios-only
//
import AVFoundation
import Foundation
import Testing

@testable import TingFi

// MARK: - 测试替身

/// 可注入目录列表 / 下载内容 / 延时 / 失败的 SMB 浏览客户端替身（actor）。
private actor FakeSMBBrowserClient: SMBBrowserClient {
    private let directories: [String: [SMBEntry]]
    private let payloads: [String: Data]
    private let downloadDelay: Duration?
    private let downloadError: SMBError?
    private(set) var listedPaths: [String] = []
    private(set) var downloadedPaths: [String] = []

    init(
        directories: [String: [SMBEntry]],
        payloads: [String: Data] = [:],
        downloadDelay: Duration? = nil,
        downloadError: SMBError? = nil
    ) {
        self.directories = directories
        self.payloads = payloads
        self.downloadDelay = downloadDelay
        self.downloadError = downloadError
    }

    func listDirectory(path: String) async throws -> [SMBEntry] {
        listedPaths.append(path)
        return directories[path] ?? []
    }

    func list(path: String) async throws -> [SMBEntry] {
        try await listDirectory(path: path)
    }

    func download(
        remotePath: String,
        to localURL: URL,
        progress: (@Sendable (Int64, Int64) -> Bool)?
    ) async throws {
        downloadedPaths.append(remotePath)
        if let downloadDelay {
            try await Task.sleep(for: downloadDelay)
        }
        if let downloadError {
            throw downloadError
        }
        let data = payloads[remotePath] ?? Data([1, 2, 3, 4])
        try data.write(to: localURL)
        _ = progress?(Int64(data.count), Int64(data.count))
    }

    func downloads() -> [String] { downloadedPaths }

    func listings() -> [String] { listedPaths }
}

/// 队列替身：只记录 loadTrack，不触碰音频路径（与 PlayerEngineQueueTests 同款最小夹具）。
@MainActor
private final class SMBBrowserQueueSeam: PlaybackQueueServing {
    private(set) var loadedStableIds: [String] = []
    var loadResult = true

    func loadTrack(_ track: Track, preservePlaybackTime: Bool) async -> Bool {
        loadedStableIds.append(track.stableId)
        return loadResult
    }

    func play() {}
    func seek(to time: Double) async {}
    func attemptManualCrossfade(targetIndex: Int) async -> Bool { false }
    func ensurePlayerStateRestored() async {}
    func cancelPendingCompletions() {}
    func stopAllCrossfadeDecks() {}
    func invalidatePreloadedNextAfterQueueChange() {}
    func savePlayerState() {}
    func tracksByStableIds(_ ids: [String]) throws -> [Track] { [] }
}

/// PlayerEngine 依赖全空实现（play 已被 seam 拦下，这些出口不会被执行）。
@MainActor
private final class SMBBrowserTestDependencies: PlaybackAudioGraphControlling,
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

// MARK: - 夹具

private struct SMBPlaybackFixture {
    let model: SMBBrowserModel
    let cache: WebDAVCacheStore
    let cacheRoot: URL
    let server: SMBServer
    let baseURL: URL
    let client: FakeSMBBrowserClient
}

private func makeEntry(_ name: String, isDirectory: Bool = false, size: Int64? = 16) -> SMBEntry {
    SMBEntry(name: name, isDirectory: isDirectory, size: isDirectory ? nil : size, modifiedDate: nil)
}

@MainActor
private func makeEngine() -> (engine: PlayerEngine, seam: SMBBrowserQueueSeam) {
    let deps = SMBBrowserTestDependencies()
    let engine = PlayerEngine(dependencies: PlayerEngineDependencies(
        audioGraph: deps,
        audioSession: deps,
        telemetry: deps,
        routing: deps
    ))
    let seam = SMBBrowserQueueSeam()
    engine.queueSeam = seam
    return (engine, seam)
}

@MainActor
private func makeFixture(
    port: Int,
    rootEntries: [SMBEntry],
    directories: [String: [SMBEntry]] = [:],
    payloads: [String: Data] = [:],
    downloadDelay: Duration? = nil,
    downloadError: SMBError? = nil
) async throws -> SMBPlaybackFixture {
    let cacheRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tingfi-smb-browser-\(UUID().uuidString)", isDirectory: true)
    let cache = WebDAVCacheStore(rootURL: cacheRoot)
    // 随机 UUID 的服务器不出现在 SMBSettingsStore（不会触发真实解析 / Keychain）。
    let server = SMBServer(
        displayName: "NAS",
        host: "127.0.0.1",
        port: port,
        share: "Music",
        username: "u"
    )
    let baseURL = try #require(SMBIdentity.baseURL(for: server))
    var tree = directories
    tree[""] = rootEntries
    let client = FakeSMBBrowserClient(
        directories: tree,
        payloads: payloads,
        downloadDelay: downloadDelay,
        downloadError: downloadError
    )
    let model = SMBBrowserModel(server: server, cache: cache, client: client)
    await model.reload()
    return SMBPlaybackFixture(
        model: model,
        cache: cache,
        cacheRoot: cacheRoot,
        server: server,
        baseURL: baseURL,
        client: client
    )
}

private func remotePath(_ name: String, directory: String = "") -> String {
    SMBIdentity.entryRemotePath(share: "Music", directory: directory, name: name)
}

private func cacheEntry(
    _ name: String,
    directory: String = "",
    size: Int64 = 16,
    fixture: SMBPlaybackFixture
) async throws {
    let remote = remotePath(name, directory: directory)
    let (part, final) = try await fixture.cache.prepare(baseURL: fixture.baseURL, remotePath: remote)
    try Data(repeating: 9, count: Int(size)).write(to: part)
    try await fixture.cache.commit(
        part: part,
        final: final,
        relativePath: WebDAVCacheLayout.relativePath(baseURL: fixture.baseURL, remotePath: remote),
        size: size,
        offlineRetained: false
    )
}

@MainActor
private func waitUntil(
    timeout: TimeInterval = 5,
    _ condition: @MainActor () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}

@MainActor
private func seedEngine(_ engine: PlayerEngine) {
    let seed = Track(stableId: "seed", title: "seed", path: "/tmp/tingfi-smb-seed.mp3")
    engine.playbackQueue = [seed]
    engine.currentIndex = 0
    engine.currentTrack = seed
}

// MARK: - 用例

@MainActor
struct SMBBrowserModelPlaybackTests {
    @Test("缓存命中：不下载当前曲；队列 = 当前目录音频顺序；后台预取其余音频")
    func cacheHitPlayQueuesDirectoryAndPrefetchesRest() async throws {
        let entries = [
            makeEntry("Album", isDirectory: true),
            makeEntry("a.mp3"),
            makeEntry("b.mp3"),
            makeEntry("notes.txt", size: 3),
        ]
        let fixture = try await makeFixture(
            port: 4445,
            rootEntries: entries,
            payloads: ["b.mp3": Data(repeating: 2, count: 16)]
        )
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        try await cacheEntry("a.mp3", fixture: fixture)
        let (engine, seam) = makeEngine()

        fixture.model.play(entries[1], engine: engine)

        let base = fixture.baseURL
        let remoteA = remotePath("a.mp3")
        let remoteB = remotePath("b.mp3")
        let stableA = SMBIdentity.stableID(baseURL: base, remotePath: remoteA)
        let stableB = SMBIdentity.stableID(baseURL: base, remotePath: remoteB)

        let played = await waitUntil {
            engine.currentTrack?.stableId == stableA && seam.loadedStableIds == [stableA]
        }
        #expect(played)
        #expect(engine.playbackQueue.map(\.stableId) == [stableA, stableB])
        #expect(engine.playbackQueue.allSatisfy { $0.source == TrackSource.smb.rawValue })
        #expect(engine.playbackQueue.allSatisfy { $0.smbServerId == fixture.server.id.uuidString })

        let stateA = fixture.model.rowStates[remoteA]
        #expect(stateA?.isDownloading == false)
        #expect(stateA?.downloadedBytes == 16)
        #expect(stateA?.errorMessage == nil)

        let prefetched = await waitUntil {
            await fixture.cache.isCached(baseURL: base, remotePath: remoteB)
        }
        #expect(prefetched)
        // A 命中缓存零下载；预取只下载 B。
        #expect(await fixture.client.downloads() == ["b.mp3"])
    }

    @Test("未缓存：下载当前曲后播；队列 Track 带 SMB 身份；预取下载其余音频")
    func cacheMissDownloadsCurrentThenPrefetchesRest() async throws {
        let entries = [makeEntry("a.mp3"), makeEntry("b.mp3")]
        let fixture = try await makeFixture(
            port: 4446,
            rootEntries: entries,
            payloads: [
                "a.mp3": Data(repeating: 1, count: 16),
                "b.mp3": Data(repeating: 2, count: 16),
            ]
        )
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        let (engine, seam) = makeEngine()

        fixture.model.play(entries[0], engine: engine)

        let base = fixture.baseURL
        let remoteA = remotePath("a.mp3")
        let remoteB = remotePath("b.mp3")
        let stableA = SMBIdentity.stableID(baseURL: base, remotePath: remoteA)
        let stableB = SMBIdentity.stableID(baseURL: base, remotePath: remoteB)

        let played = await waitUntil {
            engine.currentTrack?.stableId == stableA && seam.loadedStableIds == [stableA]
        }
        #expect(played)
        #expect(engine.playbackQueue.map(\.stableId) == [stableA, stableB])
        let trackA = try #require(engine.currentTrack)
        #expect(trackA.source == TrackSource.smb.rawValue)
        #expect(trackA.smbServerId == fixture.server.id.uuidString)
        #expect(trackA.remotePath == remoteA)
        #expect(FileManager.default.fileExists(atPath: trackA.path))

        let stateA = fixture.model.rowStates[remoteA]
        #expect(stateA?.isDownloading == false)
        #expect(stateA?.downloadedBytes == 16)
        #expect(stateA?.errorMessage == nil)

        let prefetched = await waitUntil {
            await fixture.cache.isCached(baseURL: base, remotePath: remoteB)
        }
        #expect(prefetched)
        #expect(await fixture.client.downloads() == ["a.mp3", "b.mp3"])
        #expect(fixture.model.rowStates[remoteB] == nil)
    }

    @Test("open / goUp：取消在途预取；返回目录后仍可正常播放")
    func openCancelsPrefetchAndPlayStillWorks() async throws {
        let rootEntries = [
            makeEntry("Album", isDirectory: true),
            makeEntry("a.mp3"),
            makeEntry("b.mp3"),
        ]
        let albumEntries = [makeEntry("c.flac")]
        let fixture = try await makeFixture(
            port: 4447,
            rootEntries: rootEntries,
            directories: ["Album": albumEntries],
            payloads: [
                "a.mp3": Data(repeating: 1, count: 16),
                "b.mp3": Data(repeating: 2, count: 16),
                "c.flac": Data(repeating: 3, count: 16),
            ],
            downloadDelay: .milliseconds(300)
        )
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        try await cacheEntry("a.mp3", fixture: fixture)
        let (engine, _) = makeEngine()

        fixture.model.play(rootEntries[1], engine: engine)
        let started = await waitUntil { await fixture.client.downloads().contains("b.mp3") }
        #expect(started)

        await fixture.model.open(rootEntries[0])
        #expect(fixture.model.currentPath == "Album")
        #expect(fixture.model.entries.map(\.name) == ["c.flac"])
        try? await Task.sleep(nanoseconds: 450_000_000)
        #expect(await fixture.cache.isCached(baseURL: fixture.baseURL, remotePath: remotePath("b.mp3")) == false)
        #expect(await fixture.client.downloads() == ["b.mp3"])

        await fixture.model.goUp()
        #expect(fixture.model.currentPath.isEmpty)
        #expect(fixture.model.entries.map(\.name) == ["Album", "a.mp3", "b.mp3"])

        fixture.model.play(rootEntries[2], engine: engine)
        let stableB = SMBIdentity.stableID(baseURL: fixture.baseURL, remotePath: remotePath("b.mp3"))
        let playedB = await waitUntil { engine.currentTrack?.stableId == stableB }
        #expect(playedB)
        let stableA = SMBIdentity.stableID(baseURL: fixture.baseURL, remotePath: remotePath("a.mp3"))
        #expect(engine.playbackQueue.map(\.stableId) == [stableA, stableB])
        #expect(fixture.model.rowStates[remotePath("b.mp3")]?.isDownloading == false)
        #expect(fixture.model.rowStates[remotePath("b.mp3")]?.downloadedBytes == 16)
    }

    @Test("cancelPlayback：取消在途预取与行状态；之后 play 仍正常")
    func cancelPlaybackCancelsPrefetch() async throws {
        let entries = [makeEntry("a.mp3"), makeEntry("b.mp3")]
        let fixture = try await makeFixture(
            port: 4448,
            rootEntries: entries,
            payloads: [
                "a.mp3": Data(repeating: 1, count: 16),
                "b.mp3": Data(repeating: 2, count: 16),
            ],
            downloadDelay: .milliseconds(300)
        )
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        try await cacheEntry("a.mp3", fixture: fixture)
        let (engine, _) = makeEngine()

        fixture.model.play(entries[0], engine: engine)
        let started = await waitUntil { await fixture.client.downloads().contains("b.mp3") }
        #expect(started)

        fixture.model.cancelPlayback()
        try? await Task.sleep(nanoseconds: 450_000_000)
        #expect(await fixture.cache.isCached(baseURL: fixture.baseURL, remotePath: remotePath("b.mp3")) == false)
        #expect(await fixture.client.downloads() == ["b.mp3"])

        fixture.model.play(entries[1], engine: engine)
        let stableB = SMBIdentity.stableID(baseURL: fixture.baseURL, remotePath: remotePath("b.mp3"))
        let playedB = await waitUntil { engine.currentTrack?.stableId == stableB }
        #expect(playedB)
        let stableA = SMBIdentity.stableID(baseURL: fixture.baseURL, remotePath: remotePath("a.mp3"))
        #expect(engine.playbackQueue.map(\.stableId) == [stableA, stableB])
        #expect(fixture.model.rowStates[remotePath("b.mp3")]?.isDownloading == false)
        #expect(fixture.model.rowStates[remotePath("b.mp3")]?.errorMessage == nil)
        #expect(await fixture.client.downloads() == ["b.mp3", "b.mp3"])
    }

    @Test("当前曲下载失败：行状态退出下载并记录错误；不交给引擎播放")
    func playDownloadFailureRecordsRowError() async throws {
        let entries = [makeEntry("a.mp3"), makeEntry("b.mp3")]
        let fixture = try await makeFixture(
            port: 4449,
            rootEntries: entries,
            downloadError: .connectionFailed
        )
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        let (engine, _) = makeEngine()

        fixture.model.play(entries[0], engine: engine)
        let remoteA = remotePath("a.mp3")
        let failed = await waitUntil {
            let state = fixture.model.rowStates[remoteA]
            return state?.isDownloading == false && state?.errorMessage != nil
        }
        #expect(failed)
        #expect(fixture.model.rowStates[remoteA]?.errorMessage?.isEmpty == false)
        #expect(fixture.model.error == nil)
        #expect(engine.currentTrack == nil)
        #expect(engine.playbackQueue.isEmpty)
        #expect(await fixture.client.downloads() == ["a.mp3"])
    }

    @Test("预取失败：静默跳过，不影响已起播曲目")
    func prefetchFailureDoesNotBreakPlayback() async throws {
        let entries = [makeEntry("a.mp3"), makeEntry("b.mp3")]
        let fixture = try await makeFixture(
            port: 4450,
            rootEntries: entries,
            downloadError: .connectionFailed
        )
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        try await cacheEntry("a.mp3", fixture: fixture)
        let (engine, _) = makeEngine()

        fixture.model.play(entries[0], engine: engine)
        let stableA = SMBIdentity.stableID(baseURL: fixture.baseURL, remotePath: remotePath("a.mp3"))
        let played = await waitUntil { engine.currentTrack?.stableId == stableA }
        #expect(played)
        let attempted = await waitUntil { await fixture.client.downloads().contains("b.mp3") }
        #expect(attempted)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(engine.currentTrack?.stableId == stableA)
        #expect(fixture.model.rowStates[remotePath("b.mp3")] == nil)
        #expect(await fixture.cache.isCached(baseURL: fixture.baseURL, remotePath: remotePath("b.mp3")) == false)
        #expect(fixture.model.error == nil)
    }

    @Test("playNext 缓存命中：下载零次，插入当前播放之后")
    func playNextCacheHitInsertsTrack() async throws {
        let entries = [makeEntry("a.mp3"), makeEntry("b.mp3")]
        let fixture = try await makeFixture(port: 4451, rootEntries: entries)
        defer { try? FileManager.default.removeItem(at: fixture.cacheRoot) }
        try await cacheEntry("b.mp3", fixture: fixture)
        let (engine, _) = makeEngine()
        seedEngine(engine)

        fixture.model.playNext(entries[1], engine: engine)
        let stableB = SMBIdentity.stableID(baseURL: fixture.baseURL, remotePath: remotePath("b.mp3"))
        let inserted = await waitUntil { engine.playbackQueue.count == 2 }
        #expect(inserted)
        #expect(engine.playbackQueue.map(\.stableId) == ["seed", stableB])
        let trackB = try #require(engine.playbackQueue.last)
        #expect(trackB.source == TrackSource.smb.rawValue)
        #expect(trackB.smbServerId == fixture.server.id.uuidString)
        #expect(trackB.remotePath == remotePath("b.mp3"))
        let stateB = fixture.model.rowStates[remotePath("b.mp3")]
        #expect(stateB?.isDownloading == false)
        #expect(stateB?.downloadedBytes == 16)
        #expect(stateB?.errorMessage == nil)
        #expect(await fixture.client.downloads().isEmpty)
    }

    @Test("playNext 未缓存：下载后插入；失败记录行错误；取消退出下载态")
    func playNextDownloadFailureAndCancel() async throws {
        let entries = [makeEntry("a.mp3"), makeEntry("b.mp3")]
        let payloadB = Data(repeating: 5, count: 16)

        // 未缓存 → 下载后插入
        let miss = try await makeFixture(
            port: 4452,
            rootEntries: entries,
            payloads: ["b.mp3": payloadB]
        )
        defer { try? FileManager.default.removeItem(at: miss.cacheRoot) }
        let (missEngine, _) = makeEngine()
        seedEngine(missEngine)
        miss.model.playNext(entries[1], engine: missEngine)
        let missStableB = SMBIdentity.stableID(baseURL: miss.baseURL, remotePath: remotePath("b.mp3"))
        let inserted = await waitUntil { missEngine.playbackQueue.count == 2 }
        #expect(inserted)
        #expect(missEngine.playbackQueue.map(\.stableId) == ["seed", missStableB])
        #expect(miss.model.rowStates[remotePath("b.mp3")]?.isDownloading == false)
        #expect(miss.model.rowStates[remotePath("b.mp3")]?.downloadedBytes == 16)
        #expect(await miss.client.downloads() == ["b.mp3"])
        let insertedTrack = try #require(missEngine.playbackQueue.last)
        #expect(FileManager.default.fileExists(atPath: insertedTrack.path))

        // 下载失败 → 行错误，队列不变
        let failure = try await makeFixture(
            port: 4453,
            rootEntries: entries,
            downloadError: .accessDenied
        )
        defer { try? FileManager.default.removeItem(at: failure.cacheRoot) }
        let (failEngine, _) = makeEngine()
        seedEngine(failEngine)
        failure.model.playNext(entries[1], engine: failEngine)
        let failed = await waitUntil {
            let state = failure.model.rowStates[remotePath("b.mp3")]
            return state?.isDownloading == false && state?.errorMessage != nil
        }
        #expect(failed)
        #expect(failure.model.rowStates[remotePath("b.mp3")]?.errorMessage?.isEmpty == false)
        #expect(failEngine.playbackQueue.map(\.stableId) == ["seed"])
        #expect(await failure.client.downloads() == ["b.mp3"])

        // 慢下载中 cancelPlayback → 取消并退出下载态
        let cancel = try await makeFixture(
            port: 4454,
            rootEntries: entries,
            payloads: ["b.mp3": payloadB],
            downloadDelay: .milliseconds(300)
        )
        defer { try? FileManager.default.removeItem(at: cancel.cacheRoot) }
        let (cancelEngine, _) = makeEngine()
        seedEngine(cancelEngine)
        cancel.model.playNext(entries[1], engine: cancelEngine)
        let started = await waitUntil { await cancel.client.downloads().contains("b.mp3") }
        #expect(started)
        cancel.model.cancelPlayback()
        try? await Task.sleep(nanoseconds: 450_000_000)
        #expect(cancel.model.rowStates[remotePath("b.mp3")]?.isDownloading == false)
        #expect(cancelEngine.playbackQueue.map(\.stableId) == ["seed"])
        #expect(await cancel.cache.isCached(baseURL: cancel.baseURL, remotePath: remotePath("b.mp3")) == false)
    }
}
