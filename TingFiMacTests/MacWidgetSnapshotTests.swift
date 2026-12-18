//
//  MacWidgetSnapshotTests.swift
//  TingFiMacTests
//
//  T8 macOS 小组件快照的纯逻辑口径：编解码往返、空态、损坏回落、队列截断、
//  进度重算、写盘节流、封面缺失。生产实现 = TingFi/Mac/Widget/MacWidgetSnapshot.swift。
//

import Foundation
import XCTest

final class MacWidgetSnapshotTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacWidgetSnapshotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory { try? FileManager.default.removeItem(at: tempDirectory) }
        try super.tearDownWithError()
    }

    // MARK: - 夹具

    private func makeSnapshot(
        trackId: String = "track-1",
        isPlaying: Bool = true,
        artworkFileName: String? = MacWidgetStore.artworkFileName,
        backdropFileName: String? = MacWidgetStore.backdropFileName
    ) -> MacWidgetSnapshot {
        MacWidgetSnapshot(
            trackId: trackId,
            title: "Night Drive",
            artist: "Aoi",
            album: "Blue Hour",
            durationSeconds: 240,
            positionSeconds: 42,
            isPlaying: isPlaying,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            artworkFileName: artworkFileName,
            backdropFileName: backdropFileName,
            upNext: [
                MacWidgetUpNextItem(title: "Second", artist: "Aoi", durationSeconds: 200, stableId: "track-2"),
            ],
            upNextTotalCount: 1
        )
    }

    private func makeUpcoming(_ count: Int) -> [MacWidgetUpNextItem] {
        (1 ... max(count, 1)).map { index in
            MacWidgetUpNextItem(
                title: "Track \(index)",
                artist: "Artist",
                durationSeconds: Double(index * 10),
                stableId: "track-\(index)"
            )
        }
    }

    // MARK: - 编解码

    func testRoundTripPreservesEveryField() throws {
        let snapshot = makeSnapshot()
        let data = try MacWidgetSnapshotCodec.encode(snapshot)
        let decoded = try XCTUnwrap(MacWidgetSnapshotCodec.decode(data))
        XCTAssertEqual(decoded, snapshot)
    }

    func testEmptySnapshotEncodesAndStaysEmpty() throws {
        let data = try MacWidgetSnapshotCodec.encode(.empty)
        let decoded = try XCTUnwrap(MacWidgetSnapshotCodec.decode(data))
        XCTAssertTrue(decoded.isEmpty)
        XCTAssertNil(decoded.artworkFileName)
        XCTAssertNil(decoded.backdropFileName)
        XCTAssertTrue(decoded.upNext.isEmpty)
    }

    /// 旧版 JSON（没有 backdropFileName / upNext.stableId）必须能解码，新字段回落 nil。
    func testLegacyJSONWithoutBackdropOrStableIDDecodesWithNilDefaults() throws {
        let legacy = Data(#"""
        {
          "artworkFileName": "now-playing.jpg",
          "artist": "Aoi",
          "durationSeconds": 240,
          "isPlaying": true,
          "positionSeconds": 42,
          "title": "Night Drive",
          "trackId": "track-1",
          "upNext": [{"artist": "Aoi", "durationSeconds": 200, "title": "Second"}],
          "upNextTotalCount": 1,
          "updatedAt": "2027-01-15T08:00:00Z"
        }
        """#.utf8)
        let decoded = try XCTUnwrap(MacWidgetSnapshotCodec.decode(legacy))
        XCTAssertNil(decoded.backdropFileName)
        XCTAssertNil(decoded.upNext.first?.stableId)
        XCTAssertEqual(decoded.title, "Night Drive")
        XCTAssertEqual(decoded.artworkFileName, "now-playing.jpg")
        XCTAssertFalse(decoded.isEmpty)
    }

    /// upNext 行的 stableId 往返保留（widget 点行直接播依赖它）。
    func testUpNextStableIDRoundTrip() throws {
        let snapshot = makeSnapshot()
        let decoded = try XCTUnwrap(MacWidgetSnapshotCodec.decode(MacWidgetSnapshotCodec.encode(snapshot)))
        XCTAssertEqual(decoded.upNext.map(\.stableId), ["track-2"])
        XCTAssertEqual(decoded.upNext.map(\.title), ["Second"])
    }

    func testCorruptPayloadDecodesToNilInsteadOfThrowing() {
        let garbage = Data("not-json".utf8)
        XCTAssertNil(MacWidgetSnapshotCodec.decode(garbage))
    }

    func testJSONMissingTrackIdDecodesToNil() {
        let partial = Data(#"{"title":"x"}"#.utf8)
        XCTAssertNil(MacWidgetSnapshotCodec.decode(partial))
    }

    // MARK: - 存储

    func testStoreRoundTripWritesAndReadsSnapshot() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        XCTAssertNil(store.loadSnapshot())
        let snapshot = makeSnapshot()
        try store.save(snapshot)
        XCTAssertEqual(store.loadSnapshot(), snapshot)
    }

    func testCorruptFileOnDiskLoadsAsNil() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        try Data("{".utf8).write(to: store.snapshotURL)
        XCTAssertNil(store.loadSnapshot())
    }

    func testMissingArtworkFileLoadsAsNil() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        try store.save(makeSnapshot())
        XCTAssertTrue(makeSnapshot().artworkFileName != nil)
        XCTAssertNil(store.loadArtworkData())
        XCTAssertFalse(store.hasArtwork)
    }

    func testArtworkWriteThenRemove() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        try store.writeArtwork(Data([0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(store.loadArtworkData(), Data([0xFF, 0xD8, 0xFF]))
        store.removeArtwork()
        XCTAssertNil(store.loadArtworkData())
    }

    // MARK: - 毛玻璃底图存储

    func testMissingBackdropFileLoadsAsNil() {
        let store = MacWidgetStore(directory: tempDirectory)
        XCTAssertNil(store.loadBackdropData())
        XCTAssertFalse(store.hasBackdrop)
    }

    func testBackdropWriteThenReadAndRemove() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        let payload = Data([0xFF, 0xD8, 0xFF, 0xE0])
        try store.writeBackdrop(payload)
        XCTAssertTrue(store.hasBackdrop)
        XCTAssertEqual(store.loadBackdropData(), payload)
        XCTAssertNotEqual(store.backdropURL, store.artworkURL, "底图与封面必须是两个文件")

        store.removeBackdrop()
        XCTAssertFalse(store.hasBackdrop)
        XCTAssertNil(store.loadBackdropData())
    }

    func testRemoveAllClearsSnapshotArtworkAndBackdrop() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        try store.save(makeSnapshot())
        try store.writeArtwork(Data([0xFF, 0xD8, 0xFF]))
        try store.writeBackdrop(Data([0xFF, 0xD8, 0xE0]))
        store.removeAll()
        XCTAssertNil(store.loadSnapshot())
        XCTAssertNil(store.loadArtworkData())
        XCTAssertNil(store.loadBackdropData())
    }

    // MARK: - 命令模型 / 校验 / 命令队列

    func testCommandRoundTripPreservesFields() throws {
        let command = MacWidgetCommand.make(
            .playUpNext,
            upNextStableId: "stable-9",
            now: Date(timeIntervalSince1970: 1_800_000_100),
            id: "cmd-1"
        )
        let data = try MacWidgetCommandCodec.encode(command)
        XCTAssertEqual(MacWidgetCommandCodec.decode(data), command)
    }

    func testCorruptCommandDecodesToNil() {
        XCTAssertNil(MacWidgetCommandCodec.decode(Data("not-json".utf8)))
    }

    func testCommandValidationRejectsBadCommands() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(MacWidgetCommandValidation.isValid(.make(.nextTrack, now: now, id: ""), at: now))
        XCTAssertTrue(MacWidgetCommandValidation.isValid(.make(.nextTrack, now: now), at: now))

        let stale = MacWidgetCommand.make(.nextTrack, now: now.addingTimeInterval(-MacWidgetCommand.maxAge - 1))
        XCTAssertFalse(MacWidgetCommandValidation.isValid(stale, at: now), "陈旧命令必须丢弃")

        XCTAssertFalse(
            MacWidgetCommandValidation.isValid(.make(.playUpNext, upNextStableId: "  ", now: now), at: now),
            "playUpNext 缺 stableId 必须拒绝"
        )
        XCTAssertTrue(
            MacWidgetCommandValidation.isValid(.make(.playUpNext, upNextStableId: "track-2", now: now), at: now)
        )
    }

    func testEnqueueAndDrainConsumesEachCommandOnceInOrder() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        try store.enqueueCommand(.make(.nextTrack, now: base.addingTimeInterval(1), id: "b"))
        try store.enqueueCommand(.make(.togglePlayPause, now: base, id: "a"))
        XCTAssertEqual(store.pendingCommandFiles().count, 2)

        let drained = store.drainPendingCommands(now: base.addingTimeInterval(2))
        XCTAssertEqual(drained.map(\.id), ["a", "b"])
        XCTAssertEqual(drained.map(\.action), [.togglePlayPause, .nextTrack])
        XCTAssertTrue(store.pendingCommandFiles().isEmpty, "消费即删")
        XCTAssertTrue(store.drainPendingCommands(now: base.addingTimeInterval(2)).isEmpty, "同一命令不得执行两次")
    }

    func testEnqueueSameIDOverwritesInsteadOfDuplicating() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.enqueueCommand(.make(.nextTrack, now: now, id: "same"))
        try store.enqueueCommand(.make(.nextTrack, now: now.addingTimeInterval(1), id: "same"))
        XCTAssertEqual(store.pendingCommandFiles().count, 1)
        XCTAssertEqual(store.drainPendingCommands(now: now.addingTimeInterval(2)).count, 1)
    }

    func testDrainDropsCorruptExpiredAndInvalidCommands() throws {
        let store = MacWidgetStore(directory: tempDirectory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.createDirectory(at: store.commandDirectoryURL, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.commandDirectoryURL.appendingPathComponent("corrupt.json"))
        try store.enqueueCommand(.make(.nextTrack, now: now.addingTimeInterval(-MacWidgetCommand.maxAge - 5), id: "old"))
        try store.enqueueCommand(.make(.playUpNext, upNextStableId: nil, now: now, id: "bad"))
        try store.enqueueCommand(.make(.playUpNext, upNextStableId: "track-2", now: now, id: "ok"))

        let drained = store.drainPendingCommands(now: now)
        XCTAssertEqual(drained.map(\.id), ["ok"])
        XCTAssertEqual(drained.first?.upNextStableId, "track-2")
        XCTAssertTrue(store.pendingCommandFiles().isEmpty, "损坏/过期/非法文件也必须删掉，不能反复重读")
    }

    func testCommandFileURLSanitizesIdentifier() {
        let store = MacWidgetStore(directory: tempDirectory)
        let url = store.commandFileURL(forID: "../../evil id")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, store.commandDirectoryURL.standardizedFileURL.path)
        XCTAssertEqual(url.pathExtension, "json")
    }

    // MARK: - 队列截断

    func testQueueTruncationKeepsFourAndReportsRemaining() {
        let upcoming = makeUpcoming(7)
        let truncated = MacWidgetQueuePreview.truncate(upcoming, totalCount: 7)
        XCTAssertEqual(truncated.items.count, MacWidgetQueuePreview.maxItems)
        XCTAssertEqual(truncated.items.first?.title, "Track 1")
        XCTAssertEqual(truncated.remaining, 3)
    }

    func testQueueShorterThanLimitHasNoRemaining() {
        let truncated = MacWidgetQueuePreview.truncate(makeUpcoming(2))
        XCTAssertEqual(truncated.items.count, 2)
        XCTAssertEqual(truncated.remaining, 0)
    }

    func testQueueEmptyProducesNoItemsAndNoRemaining() {
        let truncated = MacWidgetQueuePreview.truncate([], totalCount: 0)
        XCTAssertTrue(truncated.items.isEmpty)
        XCTAssertEqual(truncated.remaining, 0)
    }

    func testQueueRemainingNeverNegativeWhenTotalUnderreports() {
        let truncated = MacWidgetQueuePreview.truncate(makeUpcoming(5), totalCount: 2)
        XCTAssertEqual(truncated.items.count, 4)
        XCTAssertEqual(truncated.remaining, 0)
    }

    // MARK: - 进度

    func testProgressAdvancesWhilePlaying() {
        let snapshot = makeSnapshot()
        let later = snapshot.updatedAt.addingTimeInterval(30)
        XCTAssertEqual(MacWidgetProgress.position(snapshot: snapshot, at: later), 72, accuracy: 0.001)
    }

    func testProgressFrozenWhilePaused() {
        let snapshot = makeSnapshot(isPlaying: false)
        let later = snapshot.updatedAt.addingTimeInterval(30)
        XCTAssertEqual(MacWidgetProgress.position(snapshot: snapshot, at: later), 42, accuracy: 0.001)
    }

    func testProgressClampsAtDuration() {
        let snapshot = makeSnapshot()
        let muchLater = snapshot.updatedAt.addingTimeInterval(10_000)
        XCTAssertEqual(MacWidgetProgress.position(snapshot: snapshot, at: muchLater), 240, accuracy: 0.001)
    }

    func testProgressWithoutDurationStaysZero() {
        var snapshot = makeSnapshot()
        snapshot.durationSeconds = 0
        snapshot.upNextTotalCount = 0
        XCTAssertEqual(MacWidgetProgress.position(snapshot: snapshot, at: snapshot.updatedAt), 0)
    }

    // MARK: - 节流

    func testThrottleAlwaysAllowsTrackChangePlayPauseAndQueueChange() {
        var throttle = MacWidgetWriteThrottle()
        let now = Date()
        throttle.markWritten(at: now)
        for reason in [MacWidgetUpdateReason.trackChange, .playPause, .queueChange] {
            XCTAssertTrue(throttle.shouldWrite(reason: reason, at: now.addingTimeInterval(0.01)), reason.rawValue)
        }
    }

    func testThrottleBlocksRapidPositionWrites() {
        var throttle = MacWidgetWriteThrottle()
        let now = Date()
        XCTAssertTrue(throttle.shouldWrite(reason: .position, at: now))
        throttle.markWritten(at: now)
        XCTAssertFalse(throttle.shouldWrite(reason: .position, at: now.addingTimeInterval(1)))
        XCTAssertFalse(throttle.shouldWrite(reason: .position, at: now.addingTimeInterval(2.9)))
    }

    func testThrottleAllowsPositionAgainAfterInterval() {
        var throttle = MacWidgetWriteThrottle()
        let now = Date()
        throttle.markWritten(at: now)
        XCTAssertTrue(throttle.shouldWrite(
            reason: .position,
            at: now.addingTimeInterval(MacWidgetWriteThrottle.positionMinimumInterval)
        ))
    }
}
