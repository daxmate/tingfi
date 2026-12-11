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
        artworkFileName: String? = MacWidgetStore.artworkFileName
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
            upNext: [
                MacWidgetUpNextItem(title: "Second", artist: "Aoi", durationSeconds: 200),
            ],
            upNextTotalCount: 1
        )
    }

    private func makeUpcoming(_ count: Int) -> [MacWidgetUpNextItem] {
        (1 ... max(count, 1)).map { index in
            MacWidgetUpNextItem(title: "Track \(index)", artist: "Artist", durationSeconds: Double(index * 10))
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
        XCTAssertTrue(decoded.upNext.isEmpty)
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
