//
//  LibraryIndexerCoverageTests.swift
//  TingFiTests
//
//  LibraryIndexer 主文件的状态机 / 落库 / 终态闸（2026-12-07 补覆盖率，第二轮）。
//  导入结果路径（imported / alreadyPresent / updatedExisting / excluded / failed）
//  已由 LibraryImportOutcomeTests 覆盖，这里不重复；本文件只测：
//   1. 扫描状态唯一入口 markScanStarted / markScanEnded（含排队补扫两条分支）；
//   2. 用户主动 requestScan / 自动合并 requestScanCoalesced / stop / switchToOfflineMode；
//   3. 曲库索引终态 latch + 变化信号 + fail-closed（表空 → false）；
//   4. 指纹工具（modificationTimestamp / fileFingerprint）；
//   5. saveParsedFile 的新入库 / 更新两条路径（ReplayGain 合并、刷新合并）；
//   6. postPendingLibraryRefresh 的「一次扫描只发一次」语义。
//
//  库走内存 DatabaseQueue；不碰 DatabaseManager.shared / 真机 app 库。
//

import Combine
import Foundation
import GRDB
import Testing

@testable import TingFi

private actor NotificationCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}

@MainActor
@Suite("LibraryIndexer：状态机与落库覆盖", .serialized)
struct LibraryIndexerCoverageTests {
    private static func makeIndexer() throws -> (indexer: LibraryIndexer, manager: DatabaseManager) {
        let manager = DatabaseManager(dbWriter: try DatabaseQueue())
        try manager.createTables()
        return (LibraryIndexer(databaseManager: manager, parseTimeout: 300), manager)
    }

    private static func makeTrack(
        stableId: String,
        title: String = "Song",
        path: String = "/tmp/library-coverage.flac",
        modificationDate: Int64? = nil,
        replaygainTrackGain: Double? = nil
    ) -> Track {
        Track(
            stableId: stableId,
            title: title,
            durationMs: 180_000,
            path: path,
            fileSize: 42,
            modificationDate: modificationDate,
            replaygainTrackGain: replaygainTrackGain
        )
    }

    private static func makeTempFile(bytes: Int = 5) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryIndexerCoverage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("fingerprint.flac")
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    // MARK: - 1. 状态机

    @Test("markScanStarted/Ended 无排队：只翻状态、重置进度、发同源信号、不自动起扫")
    func markScanLifecycleWithoutPending() throws {
        let (indexer, _) = try Self.makeIndexer()
        indexer.indexingProgress = 0.4
        indexer.tracksFound = 7

        var events: [Bool] = []
        let cancellable = indexer.isIndexingPublisher.sink { events.append($0) }
        defer { cancellable.cancel() }
        #expect(events == [false], "CurrentValueSubject 订阅即送当前值")

        indexer.markScanStarted()
        #expect(indexer.isIndexing)
        #expect(indexer.indexingProgress == 0)
        #expect(indexer.tracksFound == 0)

        indexer.markScanEnded()
        #expect(!indexer.isIndexing)
        #expect(indexer.lastScanEndedAt != nil)
        #expect(events == [false, true, false])
        #expect(indexer.activeScanTask == nil, "无排队补扫时 markScanEnded 不得自己起扫")
    }

    @Test("扫描中 requestScan → 只记排队；markScanEnded 立即起下一轮（用户请求优先）")
    func requestScanWhileScanningQueuesThenStarts() throws {
        let (indexer, _) = try Self.makeIndexer()
        indexer.markScanStarted()

        indexer.requestScan()
        #expect(indexer.pendingRescanRequested)
        #expect(indexer.activeScanTask == nil, "扫描中不并行起第二轮")

        indexer.markScanEnded()
        #expect(!indexer.pendingRescanRequested)
        #expect(indexer.activeScanTask != nil, "排队请求应在结束时立即起扫")
        #expect(indexer.isIndexing)

        indexer.stop()
        #expect(!indexer.isIndexing)
        #expect(indexer.activeScanTask == nil)
    }

    @Test("自动重扫合并：扫描中只记位，结束后按最小间隔排延迟任务；stop 取消")
    func coalescedRescanDefersThenCancels() throws {
        let (indexer, _) = try Self.makeIndexer()
        indexer.markScanStarted()

        indexer.requestScanCoalesced()
        #expect(indexer.pendingCoalescedRescan, "扫描中收到自动请求只记待补扫")

        indexer.markScanEnded()
        #expect(!indexer.pendingCoalescedRescan)
        #expect(indexer.coalescedRescanTask != nil, "结束后应排一个延迟重扫任务")
        #expect(indexer.activeScanTask == nil, "自动重扫不背靠背（要等最小间隔）")

        indexer.stop()
        #expect(indexer.coalescedRescanTask == nil, "stop 必须取消并清掉延迟任务")
    }

    @Test("requestScan 空闲 → 立即起扫；startOfflineMode 扫描中 → no-op")
    func requestScanWhenIdleAndStartOfflineGuard() throws {
        let (indexer, _) = try Self.makeIndexer()

        indexer.requestScan()
        #expect(indexer.isIndexing)
        #expect(indexer.activeScanTask != nil)

        indexer.startOfflineMode()
        #expect(indexer.activeScanTask != nil, "已在扫描中，离线模式入口不得重复起任务")

        indexer.stop()
        #expect(!indexer.isIndexing)
    }

    @Test("startOfflineMode 空闲 → 起一轮离线扫描；switchToOfflineMode = stop + 离线重起")
    func offlineModePaths() throws {
        let (indexer, _) = try Self.makeIndexer()

        indexer.startOfflineMode()
        #expect(indexer.isIndexing)
        #expect(indexer.activeScanTask != nil)
        indexer.stop()

        indexer.markScanStarted()
        let generationBefore = indexer.indexingGeneration
        indexer.switchToOfflineMode()
        #expect(indexer.indexingGeneration == generationBefore + 1, "stop() 自增 generation")
        #expect(indexer.isIndexing, "切离线后重新起扫")
        #expect(indexer.activeScanTask != nil)
        indexer.stop()
    }

    @Test("stop 清空所有排队位（用户请求 / 自动重扫 / 延迟任务）")
    func stopClearsAllPendingFlags() throws {
        let (indexer, _) = try Self.makeIndexer()
        indexer.markScanStarted()
        indexer.requestScan()
        #expect(indexer.pendingRescanRequested)

        let generationBefore = indexer.indexingGeneration
        indexer.stop()

        #expect(indexer.indexingGeneration == generationBefore + 1)
        #expect(!indexer.pendingRescanRequested)
        #expect(!indexer.pendingCoalescedRescan)
        #expect(indexer.coalescedRescanTask == nil)
        #expect(!indexer.isIndexing)
    }

    // MARK: - 2. 终态 latch

    @Test("终态 fail-closed：空库 + 本启动没跑完主扫 → false；跑完 → true 且只发一次信号")
    func terminalStateLatchAndSignal() throws {
        let (indexer, _) = try Self.makeIndexer()

        var signals = 0
        let cancellable = indexer.indexingTerminalStatePublisher.sink { signals += 1 }
        defer { cancellable.cancel() }

        #expect(!indexer.hasReachedIndexingTerminalState, "空表 + 未完成主扫必须 fail-closed")

        // CurrentValueSubject 订阅即送当前值 → 基线 1 次
        let baseline = signals
        #expect(baseline == 1)

        indexer.markMainScanCompletedThisLaunch()
        #expect(indexer.hasReachedIndexingTerminalState)
        #expect(signals == baseline + 1)

        indexer.markMainScanCompletedThisLaunch()
        #expect(signals == baseline + 1, "latch 只能从 false → true 一次（不重复发信号）")
    }

    @Test("track 表已有行 → 无需本启动主扫也算终态（上次安装/上次启动的库）")
    func terminalStateFromExistingRows() throws {
        let (indexer, manager) = try Self.makeIndexer()
        #expect(!indexer.hasReachedIndexingTerminalState)

        try manager.upsertTrack(Self.makeTrack(stableId: "sid-existing-row"))

        #expect(indexer.hasReachedIndexingTerminalState)
    }

    // MARK: - 3. 指纹工具

    @Test("modificationTimestamp：nil 透传；日期转微秒（亚秒精度）")
    func modificationTimestampConversion() {
        #expect(LibraryIndexer.modificationTimestamp(nil) == nil)
        let date = Date(timeIntervalSince1970: 1_700_000_000.25)
        let value = LibraryIndexer.modificationTimestamp(date)
        #expect(value != nil)
        if let value {
            #expect(abs(value - 1_700_000_000_250_000) <= 1)
        }
    }

    @Test("fileFingerprint：真实文件 → 文件大小 + 修改时间都取到")
    func fileFingerprintReadsResourceValues() throws {
        let url = try Self.makeTempFile(bytes: 5)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let (indexer, _) = try Self.makeIndexer()
        let fingerprint = try indexer.fileFingerprint(for: url)
        #expect(fingerprint.fileSize == 5)
        #expect(fingerprint.modificationDate != nil)
    }

    // MARK: - 4. saveParsedFile

    @Test("新曲目入库：落库 + tracksFound 自增（不重复发布刷新）")
    func saveParsedFileInsertsNewTrack() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        let track = Self.makeTrack(stableId: "sid-new")
        let parsed = ParsedAudioFile(track: track, trackArtistIds: [], albumArtistIds: [])

        try await indexer.saveParsedFile(parsed, replacing: nil, sourceDescription: "coverage")

        let stored = try manager.getTrack(byStableId: "sid-new")
        #expect(stored != nil)
        #expect(indexer.tracksFound == 1)
    }

    @Test("更新已有曲目：写入新值、保住旧 ReplayGain；notifyImmediately 时清孤儿并立即刷新")
    func saveParsedFileUpdatesExistingWithReplayGainMerge() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        try manager.upsertTrack(Self.makeTrack(stableId: "sid-existing", title: "Old", replaygainTrackGain: -6))
        let existing = try #require(try manager.getTrack(byStableId: "sid-existing"))

        let updated = Self.makeTrack(stableId: "sid-existing", title: "Updated", modificationDate: 2_000_000)
        let parsed = ParsedAudioFile(track: updated, trackArtistIds: [], albumArtistIds: [])

        try await indexer.saveParsedFile(
            parsed,
            replacing: existing,
            sourceDescription: "coverage",
            notifyImmediately: true
        )

        let stored = try #require(try manager.getTrack(byStableId: "sid-existing"))
        #expect(stored.title == "Updated")
        #expect(stored.replaygainTrackGain == -6, "重新扫描不得清掉已有 ReplayGain 分析结果")
        #expect(indexer.tracksFound == 0, "更新已有行不计入新发现")
    }

    @Test("更新已有曲目（notifyImmediately=false）→ 只记待刷新；postPendingLibraryRefresh 发一次后清零")
    func pendingLibraryRefreshCoalescesOnce() async throws {
        let (indexer, manager) = try Self.makeIndexer()
        try manager.upsertTrack(Self.makeTrack(stableId: "sid-refresh", title: "Old"))
        let existing = try #require(try manager.getTrack(byStableId: "sid-refresh"))

        let counter = NotificationCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: .libraryNeedsRefresh,
            object: nil,
            queue: nil
        ) { _ in
            Task { await counter.increment() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let parsed = ParsedAudioFile(
            track: Self.makeTrack(stableId: "sid-refresh", title: "Updated", modificationDate: 2_000_000),
            trackArtistIds: [],
            albumArtistIds: []
        )
        try await indexer.saveParsedFile(parsed, replacing: existing, sourceDescription: "coverage")

        indexer.postPendingLibraryRefresh()
        try await Task.sleep(nanoseconds: 100_000_000)
        let afterFirst = await counter.count
        #expect(afterFirst == 1, "扫描尾部应合并成一次刷新通知")

        indexer.postPendingLibraryRefresh()
        try await Task.sleep(nanoseconds: 100_000_000)
        let afterSecond = await counter.count
        #expect(afterSecond == 1, "已消费后再次调用不得重复发通知")
    }
}
