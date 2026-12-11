//
//  RadioControllerTests.swift
//  TingFiMacTests
//
//  T13 种子电台：控制器编排（开始 / 结束 / 续批 / 模式 / 持久化 / 损坏降级）。
//  播放器与曲库都用替身；不依赖 PlayerEngine / DatabaseManager。
//

import Foundation
import XCTest

@MainActor
private final class FakeRadioDriver: RadioPlaybackDriving {
    var queue: [String]
    var index: Int
    var current: String?
    var acceptsStart = true
    private(set) var restoredSnapshot: RadioQueueSnapshot?
    private(set) var observedHandler: (@MainActor () -> Void)?
    private(set) var startCalls: [(seed: String, queue: [String])] = []

    init(queue: [String], index: Int = 0) {
        self.queue = queue
        self.index = index
        current = queue.isEmpty ? nil : queue[index]
    }

    var currentQueueStableIds: [String] { queue }
    var currentTrackStableId: String? { current }
    var remainingTrackCount: Int { max(0, queue.count - index - 1) }

    func snapshot() -> RadioQueueSnapshot? {
        queue.isEmpty ? nil : RadioQueueSnapshot(queueStableIds: queue, currentIndex: index)
    }

    func startRadio(seedStableId: String, queueStableIds: [String]) async -> Bool {
        startCalls.append((seedStableId, queueStableIds))
        guard acceptsStart else { return false }
        queue = queueStableIds
        index = 0
        current = seedStableId
        return true
    }

    func appendToQueue(_ stableIds: [String]) -> Int {
        queue.append(contentsOf: stableIds)
        return stableIds.count
    }

    func restore(_ snapshot: RadioQueueSnapshot) {
        restoredSnapshot = snapshot
        queue = snapshot.queueStableIds
        index = min(max(0, snapshot.currentIndex), max(0, queue.count - 1))
        current = queue.isEmpty ? nil : queue[index]
    }

    func observeTrackChanges(_ handler: (@MainActor () -> Void)?) {
        observedHandler = handler
    }

    func fireTrackChanged() {
        observedHandler?()
    }
}

private struct FakeRadioLibrary: RadioLibraryLoading {
    let snapshot: RadioLibrarySnapshot?

    func load() async -> RadioLibrarySnapshot? { snapshot }
}

@MainActor
final class RadioControllerTests: XCTestCase {
    // MARK: - Fixtures

    private func makeLibrary(count: Int = 80) -> RadioLibrarySnapshot {
        var tracks: [RadioTrack] = [
            RadioTrack(
                stableId: "seed",
                artistKey: "a",
                genreKey: "rock",
                popularity: 0.6,
                isRecentlyPlayed: false,
                isBlacklisted: false
            ),
        ]
        for index in 0 ..< count {
            tracks.append(
                RadioTrack(
                    stableId: "t\(index)",
                    artistKey: "artist\(index % 9)",
                    genreKey: index % 2 == 0 ? "rock" : "jazz",
                    popularity: Double(index % 10) / 10,
                    isRecentlyPlayed: false,
                    isBlacklisted: false
                )
            )
        }
        return RadioLibrarySnapshot(tracks: tracks)
    }

    private func makeURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("radio-tests-\(UUID().uuidString).json")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func makeController(
        driver: FakeRadioDriver,
        library: RadioLibrarySnapshot?,
        url: URL,
        seed: UInt64 = 42
    ) -> RadioController {
        RadioController(
            driver: driver,
            librarySource: FakeRadioLibrary(snapshot: library),
            store: RadioSessionStore(url: url),
            randomSeedProvider: { seed }
        )
    }

    // MARK: - 开始 / 结束

    func testStartRadioPlaysSeedAndReplacesQueueWithInitialBatch() async {
        let driver = FakeRadioDriver(queue: ["old1", "old2"])
        let url = makeURL()
        let controller = makeController(driver: driver, library: makeLibrary(), url: url)

        let started = await controller.startRadio(trackStableId: "seed")

        XCTAssertTrue(started)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.mode, .standard)
        XCTAssertEqual(driver.queue.first, "seed")
        XCTAssertEqual(driver.queue.count, RadioSessionPolicy.initialBatchSize)
        XCTAssertEqual(Set(driver.queue).count, driver.queue.count, "队列内不得重复")
        XCTAssertEqual(driver.startCalls.count, 1)
        XCTAssertNotNil(driver.observedHandler, "开始电台后必须订阅曲目切换")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "会话必须落盘")
    }

    func testEndRadioRestoresSnapshotWithoutJumping() async {
        let driver = FakeRadioDriver(queue: ["old1", "old2", "old3"], index: 1)
        let controller = makeController(driver: driver, library: makeLibrary(), url: makeURL())
        _ = await controller.startRadio(trackStableId: "seed")

        // 电台播到第 2 首（模拟当前曲目来自电台队列）。
        driver.queue = ["seed", "t1", "t2"]
        driver.index = 1
        driver.current = "t1"

        controller.endRadio()

        XCTAssertFalse(controller.isActive)
        XCTAssertNil(driver.observedHandler)
        XCTAssertEqual(driver.restoredSnapshot?.queueStableIds, ["old1", "old2", "old3"])
        XCTAssertEqual(driver.restoredSnapshot?.currentIndex, 1)
    }

    func testEndRadioWithoutSnapshotStillClearsSession() async {
        let url = makeURL()
        // 开始前队列为空 → 没有可恢复的快照。
        let driver = FakeRadioDriver(queue: [])
        let controller = makeController(driver: driver, library: makeLibrary(), url: url)
        _ = await controller.startRadio(trackStableId: "seed")

        controller.endRadio()

        XCTAssertFalse(controller.isActive)
        XCTAssertNil(driver.restoredSnapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: - 续批

    func testRefillAppendsTwentyTracksWhenQueueRunsLow() async {
        let driver = FakeRadioDriver(queue: [])
        let controller = makeController(driver: driver, library: makeLibrary(), url: makeURL())
        _ = await controller.startRadio(trackStableId: "seed")

        driver.queue = Array(driver.queue.prefix(3))
        driver.index = 0
        driver.current = driver.queue.first

        let appended = await controller.refillNow()

        XCTAssertEqual(appended, RadioSessionPolicy.refillBatchSize)
        XCTAssertEqual(driver.queue.count, 3 + RadioSessionPolicy.refillBatchSize)
        XCTAssertEqual(Set(driver.queue).count, driver.queue.count, "续批不得引入重复")
    }

    func testRefillFailureDoesNotLoopOrThrow() async {
        let url = makeURL()
        let driver = FakeRadioDriver(queue: [])
        let first = makeController(driver: driver, library: makeLibrary(), url: url)
        _ = await first.startRadio(trackStableId: "seed")

        let secondDriver = FakeRadioDriver(queue: Array(driver.queue.prefix(3)))
        let second = RadioController(
            driver: secondDriver,
            librarySource: FakeRadioLibrary(snapshot: nil),
            store: RadioSessionStore(url: url),
            randomSeedProvider: { 1 }
        )
        XCTAssertTrue(second.isActive, "持久化会话应在重启后恢复")

        let firstAttempt = await second.refillNow()
        let secondAttempt = await second.refillNow()
        XCTAssertEqual(firstAttempt, 0)
        XCTAssertEqual(secondAttempt, 0)
        XCTAssertEqual(secondDriver.queue.count, 3, "续批失败不得改队列")
    }

    func testTrackChangeWithForeignQueueEndsRadioWithoutRestore() async {
        let driver = FakeRadioDriver(queue: [])
        let controller = makeController(driver: driver, library: makeLibrary(), url: makeURL())
        _ = await controller.startRadio(trackStableId: "seed")

        // 用户点播了别的歌：队列里不再有任何本会话发放的曲目。
        driver.queue = ["foreign1", "foreign2"]
        driver.index = 1
        driver.current = "foreign2"
        driver.fireTrackChanged()

        XCTAssertFalse(controller.isActive)
        XCTAssertNil(driver.restoredSnapshot, "队列已被用户替换时不得回滚快照")
    }

    func testTrackChangeRefillsWhenRemainingBelowThreshold() async {
        let driver = FakeRadioDriver(queue: [])
        let controller = makeController(driver: driver, library: makeLibrary(), url: makeURL())
        _ = await controller.startRadio(trackStableId: "seed")

        driver.queue = Array(driver.queue.prefix(4)) // 剩余 3 < 5
        driver.index = 0
        driver.current = driver.queue.first
        // 直接 await 续批入口，避免依赖异步 Task 调度；触发点契约由 RadioMenuContractTests 守护。
        let appended = await controller.refillNow()

        XCTAssertEqual(appended, RadioSessionPolicy.refillBatchSize)
    }

    // MARK: - 模式

    func testModeChangeDoesNotTouchPlaybackQueue() async {
        let driver = FakeRadioDriver(queue: [])
        let controller = makeController(driver: driver, library: makeLibrary(), url: makeURL())
        _ = await controller.startRadio(trackStableId: "seed")
        let queueBefore = driver.queue

        let changedToLike = await controller.setMode(.moreLike)
        XCTAssertTrue(changedToLike)
        XCTAssertEqual(controller.mode, .moreLike)
        XCTAssertEqual(driver.queue, queueBefore, "模式微调不得动已入队曲目")

        let changedToObscure = await controller.setMode(.moreObscure)
        XCTAssertTrue(changedToObscure)
        XCTAssertEqual(controller.mode, .moreObscure)
        XCTAssertEqual(driver.queue, queueBefore)
    }

    // MARK: - 持久化

    func testSessionSurvivesRestart() async {
        let url = makeURL()
        let driver = FakeRadioDriver(queue: [])
        let first = makeController(driver: driver, library: makeLibrary(), url: url)
        _ = await first.startRadio(trackStableId: "seed")
        let seed = first.session?.seed

        let second = makeController(
            driver: FakeRadioDriver(queue: []),
            library: makeLibrary(),
            url: url
        )

        XCTAssertTrue(second.isActive)
        XCTAssertEqual(second.session?.seed, seed)
        XCTAssertEqual(second.session?.issuedTrackIds, first.session?.issuedTrackIds)
    }

    func testCorruptStateExitsCleanlyAndRemovesFile() {
        let url = makeURL()
        try? Data("not a radio session".utf8).write(to: url)

        let controller = makeController(
            driver: FakeRadioDriver(queue: []),
            library: makeLibrary(),
            url: url
        )

        XCTAssertFalse(controller.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSchemaMismatchExitsCleanly() throws {
        let url = makeURL()
        var session = RadioSession.make(
            seedStableId: "seed",
            library: makeLibrary(),
            randomSeed: 1
        )!
        session.version = RadioSession.schemaVersion + 1
        try JSONEncoder().encode(session).write(to: url)

        let controller = makeController(
            driver: FakeRadioDriver(queue: []),
            library: makeLibrary(),
            url: url
        )

        XCTAssertFalse(controller.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
