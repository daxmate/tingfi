//
//  SyncPlaybackRemoteTests.swift
//  TingFiMacTests
//
//  T14（2026-12-11）iPhone 遥控 Mac 播放：协议 / 钳制 / revision / 授权 / 形状契约。
//  纯逻辑，无网络、无模拟器。
//

import XCTest

// MARK: - 协议编解码

final class SyncPlaybackProtocolTests: XCTestCase {
    private let allCommands: [SyncPlaybackCommand] = [
        .hello, .toggle, .play, .pause, .next, .previous,
        .seek(seconds: 12.5), .setVolume(0.4), .fetchQueue,
        .jumpToQueueIndex(7), .playTrack(stableID: "abc", queueStableIDs: []),
        .playTrack(stableID: "abc", queueStableIDs: ["a", "b", "c"]),
        .searchLibrary(query: "周杰伦", limit: 20),
    ]

    func testAllCommandsRoundtrip() throws {
        for (index, command) in allCommands.enumerated() {
            let envelope = SyncPlaybackCommand.envelope(for: command, requestID: UInt64(index + 1))
            let data = try envelope.encoded()
            let decoded = try XCTUnwrap(SyncPlaybackCommandEnvelope.decode(from: data))
            XCTAssertEqual(decoded.requestID, envelope.requestID)
            XCTAssertEqual(try SyncPlaybackCommandCodec.parse(decoded), command)
        }
    }

    func testPlayTrackQueuePayloadRoundtripAndLegacyFallback() throws {
        let withQueue = SyncPlaybackCommand.playTrack(stableID: "b", queueStableIDs: ["a", "b", "c"])
        let encoded = try SyncPlaybackCommand.envelope(for: withQueue, requestID: 8).encoded()
        let decoded = try XCTUnwrap(SyncPlaybackCommandEnvelope.decode(from: encoded))
        XCTAssertEqual(decoded.payload?.queueStableIDs, ["a", "b", "c"])
        XCTAssertEqual(try SyncPlaybackCommandCodec.parse(decoded), withQueue)

        let withoutQueue = SyncPlaybackCommand.playTrack(stableID: "b", queueStableIDs: [])
        let emptyEnvelope = SyncPlaybackCommand.envelope(for: withoutQueue, requestID: 9)
        XCTAssertNil(emptyEnvelope.payload?.queueStableIDs)
        XCTAssertEqual(try SyncPlaybackCommandCodec.parse(emptyEnvelope), withoutQueue)

        let legacy = Data(#"{"version":1,"requestID":10,"command":"playTrack","payload":{"stableID":"b"}}"#.utf8)
        let legacyEnvelope = try XCTUnwrap(SyncPlaybackCommandEnvelope.decode(from: legacy))
        XCTAssertEqual(try SyncPlaybackCommandCodec.parse(legacyEnvelope), .playTrack(stableID: "b", queueStableIDs: []))
    }

    func testCorruptCommandPayloadReturnsNil() {
        XCTAssertNil(SyncPlaybackCommandEnvelope.decode(from: Data("not json".utf8)))
        XCTAssertNil(SyncPlaybackCommandEnvelope.decode(from: Data()))
    }

    func testUnsupportedVersionIsRejected() {
        let envelope = SyncPlaybackCommandEnvelope(
            version: 99,
            requestID: 3,
            command: "toggle",
            payload: nil
        )
        XCTAssertThrowsError(try SyncPlaybackCommandCodec.parse(envelope)) { error in
            XCTAssertEqual(error as? SyncPlaybackCodecError, .unsupportedVersion(99))
        }
    }

    func testUnknownCommandIsRejected() {
        let envelope = SyncPlaybackCommandEnvelope(
            version: 1,
            requestID: 4,
            command: "deleteEverything",
            payload: nil
        )
        XCTAssertThrowsError(try SyncPlaybackCommandCodec.parse(envelope)) { error in
            XCTAssertEqual(error as? SyncPlaybackCodecError, .unknownCommand("deleteEverything"))
        }
    }

    func testEmptySearchQueryIsRejected() {
        let envelope = SyncPlaybackCommand.envelope(
            for: .searchLibrary(query: "   ", limit: 20),
            requestID: 5
        )
        XCTAssertThrowsError(try SyncPlaybackCommandCodec.parse(envelope)) { error in
            XCTAssertEqual(error as? SyncPlaybackCodecError, .invalidArgument("query"))
        }
    }

    func testSearchLimitClamped() throws {
        let envelope = SyncPlaybackCommand.envelope(
            for: .searchLibrary(query: "abc", limit: 1000),
            requestID: 6
        )
        XCTAssertEqual(
            try SyncPlaybackCommandCodec.parse(envelope),
            .searchLibrary(query: "abc", limit: 50)
        )
    }

    func testSeekAndVolumeClamp() {
        XCTAssertEqual(SyncPlaybackLimits.clampSeek(999, duration: 120), 120)
        XCTAssertEqual(SyncPlaybackLimits.clampSeek(-5, duration: 120), 0)
        XCTAssertEqual(SyncPlaybackLimits.clampSeek(.nan, duration: 120), 0)
        XCTAssertEqual(SyncPlaybackLimits.clampSeek(10, duration: 0), 0)
        XCTAssertEqual(SyncPlaybackLimits.clampVolume(2), 1)
        XCTAssertEqual(SyncPlaybackLimits.clampVolume(-1), 0)
        XCTAssertEqual(SyncPlaybackLimits.clampVolume(.nan), 0)
    }

    func testSearchLimitClampBounds() {
        XCTAssertEqual(SyncPlaybackLimits.clampSearchLimit(0), 1)
        XCTAssertEqual(SyncPlaybackLimits.clampSearchLimit(-8), 1)
        XCTAssertEqual(SyncPlaybackLimits.clampSearchLimit(51), 50)
        XCTAssertEqual(SyncPlaybackLimits.clampSearchLimit(20), 20)
    }

    func testRevisionGateDropsOutOfOrderStates() {
        var gate = SyncPlaybackRevisionGate()
        XCTAssertTrue(gate.accept(1))
        XCTAssertFalse(gate.accept(1))
        XCTAssertTrue(gate.accept(2))
        XCTAssertFalse(gate.accept(1))
        XCTAssertFalse(gate.accept(0))
        XCTAssertTrue(gate.accept(3))
    }

    func testQueueWindowTruncatesAroundCurrentAndKeepsTotal() {
        let tracks = makeTracks(count: 500)
        let window = SyncPlaybackQueueWindow.make(items: tracks, currentIndex: 250, maxItems: 100)
        XCTAssertEqual(window.total, 500)
        XCTAssertEqual(window.items.count, 100)
        XCTAssertEqual(window.offset, 200)
        XCTAssertEqual(window.currentIndex, 250)
        XCTAssertEqual(window.items.first?.stableID, "track-200")
        XCTAssertEqual(window.items.last?.stableID, "track-299")
    }

    func testQueueWindowClampsAtEdges() {
        let tracks = makeTracks(count: 500)
        let start = SyncPlaybackQueueWindow.make(items: tracks, currentIndex: 2, maxItems: 100)
        XCTAssertEqual(start.offset, 0)
        XCTAssertEqual(start.items.count, 100)

        let end = SyncPlaybackQueueWindow.make(items: tracks, currentIndex: 499, maxItems: 100)
        XCTAssertEqual(end.offset, 400)
        XCTAssertEqual(end.items.count, 100)
        XCTAssertEqual(end.items.last?.stableID, "track-499")
    }

    func testQueueWindowSmallerThanLimit() {
        let tracks = makeTracks(count: 10)
        let window = SyncPlaybackQueueWindow.make(items: tracks, currentIndex: 4, maxItems: 200)
        XCTAssertEqual(window.total, 10)
        XCTAssertEqual(window.offset, 0)
        XCTAssertEqual(window.items.count, 10)
    }

    func testEmptyStateRoundtrip() throws {
        let state = SyncPlaybackState.empty(nowMillis: 123)
        let envelope = SyncPlaybackStateEnvelope.state(state, revision: 9)
        let decoded = try XCTUnwrap(
            SyncPlaybackStateEnvelope.decode(from: try envelope.encoded())
        )
        XCTAssertEqual(decoded, envelope)
        XCTAssertTrue(decoded.state?.queue.items.isEmpty == true)
        XCTAssertNil(decoded.state?.currentTrack)
    }

    func testStateWithArtworkRoundtrip() throws {
        let track = SyncPlaybackTrack(
            stableID: "s1",
            title: "Title",
            artist: "Artist",
            album: "Album",
            duration: 200,
            artworkJPEG: Data([0xFF, 0xD8, 0xFF])
        )
        let state = SyncPlaybackState(
            currentTrack: track,
            position: 42,
            isPlaying: true,
            volume: 0.7,
            queue: SyncPlaybackQueueWindow.make(items: [track], currentIndex: 0),
            updatedAtMillis: 1
        )
        let envelope = SyncPlaybackStateEnvelope.state(state, revision: 10)
        let decoded = try XCTUnwrap(
            SyncPlaybackStateEnvelope.decode(from: try envelope.encoded())
        )
        XCTAssertEqual(decoded.state?.currentTrack?.artworkJPEG, Data([0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(decoded.revision, 10)
    }

    func testStateDecodeRejectsUnknownVersionAndCorruption() throws {
        let good = try SyncPlaybackStateEnvelope.state(.empty(), revision: 1).encoded()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        json["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(SyncPlaybackStateEnvelope.decode(from: future))
        XCTAssertNil(SyncPlaybackStateEnvelope.decode(from: Data("broken".utf8)))
    }

    private func makeTracks(count: Int) -> [SyncPlaybackTrack] {
        (0 ..< count).map {
            SyncPlaybackTrack(stableID: "track-\($0)", title: "Track \($0)", duration: 100)
        }
    }
}

// MARK: - 封面合并

final class SyncPlaybackArtworkMergeTests: XCTestCase {
    private let artwork = Data([0xFF, 0xD8, 0xFF, 0xE0])

    private func makeState(stableID: String?, artwork: Data?) -> SyncPlaybackState {
        SyncPlaybackState(
            currentTrack: stableID.map {
                SyncPlaybackTrack(stableID: $0, title: "Track", duration: 100, artworkJPEG: artwork)
            },
            position: 1,
            isPlaying: true,
            volume: 0.5,
            queue: .empty,
            updatedAtMillis: 1
        )
    }

    func testSameTrackKeepsPreviousArtwork() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let incoming = makeState(stableID: "a", artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        XCTAssertEqual(merged.currentTrack?.artworkJPEG, artwork)
    }

    func testDifferentTrackDoesNotInheritArtwork() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let incoming = makeState(stableID: "b", artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        XCTAssertNil(merged.currentTrack?.artworkJPEG)
    }

    func testIncomingArtworkTakesPriority() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let fresh = Data([0xFF, 0xD8, 0x00, 0x01])
        let incoming = makeState(stableID: "a", artwork: fresh)
        let merged = incoming.preservingArtwork(from: previous)
        XCTAssertEqual(merged.currentTrack?.artworkJPEG, fresh)
    }

    func testNoPreviousStatePassesThrough() {
        let incoming = makeState(stableID: "a", artwork: artwork)
        let merged = incoming.preservingArtwork(from: nil)
        XCTAssertEqual(merged, incoming)
    }

    func testClearedTrackStaysCleared() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let incoming = makeState(stableID: nil, artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        XCTAssertNil(merged.currentTrack)
        XCTAssertEqual(merged, incoming)
    }
}

// MARK: - 授权 / 路由

@MainActor
final class SyncPlaybackRouterTests: XCTestCase {
    func testUnpairedSessionIsRejectedBeforeExecution() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { false },
            isEnabled: { true }
        )
        let reply = await router.route(try commandData(.toggle))
        XCTAssertEqual(reply.error, SyncPlaybackErrorCode.notPaired.rawValue)
        XCTAssertTrue(executor.commands.isEmpty)
    }

    func testDisabledSwitchRejectsEveryCommand() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { false }
        )
        for command in [SyncPlaybackCommand.toggle, .next, .seek(seconds: 5)] {
            let reply = await router.route(try commandData(command))
            XCTAssertEqual(reply.error, SyncPlaybackErrorCode.disabled.rawValue)
        }
        XCTAssertTrue(executor.commands.isEmpty)
    }

    func testHelloReturnsSnapshotAndMonotonicRevisions() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let first = await router.route(try commandData(.hello, requestID: 7))
        let second = await router.route(try commandData(.hello, requestID: 8))
        XCTAssertNil(first.error)
        XCTAssertEqual(first.requestID, 7)
        XCTAssertEqual(first.revision, 1)
        XCTAssertEqual(second.revision, 2)
        XCTAssertEqual(first.state?.currentTrack?.stableID, "current")
    }

    func testToggleExecutesOnce() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let reply = await router.route(try commandData(.toggle, requestID: 11))
        XCTAssertNil(reply.error)
        XCTAssertEqual(reply.requestID, 11)
        XCTAssertEqual(reply.revision, 0)
        XCTAssertEqual(executor.commands, [.toggle])
    }

    func testSeekIsClampedToTrackDuration() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        _ = await router.route(try commandData(.seek(seconds: 999), requestID: 1))
        XCTAssertEqual(executor.commands, [.seek(seconds: 120)])
    }

    func testVolumeIsClamped() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        _ = await router.route(try commandData(.setVolume(3), requestID: 1))
        _ = await router.route(try commandData(.setVolume(-3), requestID: 2))
        XCTAssertEqual(executor.commands, [.setVolume(1), .setVolume(0)])
    }

    func testSearchLimitClampedAndEmptyQueryRejected() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let reply = await router.route(
            try commandData(.searchLibrary(query: "abc", limit: 999), requestID: 3)
        )
        XCTAssertEqual(executor.searched.last?.query, "abc")
        XCTAssertEqual(executor.searched.last?.limit, 50)
        XCTAssertEqual(reply.searchResults?.count, 1)

        let empty = await router.route(
            try commandData(.searchLibrary(query: "  ", limit: 5), requestID: 4)
        )
        XCTAssertEqual(empty.error, SyncPlaybackErrorCode.invalidArgument.rawValue)
    }

    func testUnknownStableIDReturnsNotFound() async throws {
        let executor = FakePlaybackExecutor()
        executor.executeResult = .notFound
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let reply = await router.route(try commandData(.playTrack(stableID: "missing", queueStableIDs: []), requestID: 9))
        XCTAssertEqual(reply.error, SyncPlaybackErrorCode.notFound.rawValue)
    }

    func testPlayTrackWithQueuePassesThroughRouter() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let command = SyncPlaybackCommand.playTrack(stableID: "b", queueStableIDs: ["a", "b", "c"])
        let reply = await router.route(try commandData(command, requestID: 12))
        XCTAssertNil(reply.error)
        XCTAssertEqual(reply.requestID, 12)
        XCTAssertEqual(executor.commands, [command])
    }

    func testUnknownCommandAndVersionReturnExplicitErrors() async throws {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let unknown = SyncPlaybackCommandEnvelope(
            version: 1, requestID: 21, command: "explode", payload: nil
        )
        let unknownReply = await router.route(try unknown.encoded())
        XCTAssertEqual(unknownReply.error, SyncPlaybackErrorCode.unknownCommand.rawValue)

        let future = SyncPlaybackCommandEnvelope(
            version: 9, requestID: 22, command: "toggle", payload: nil
        )
        let futureReply = await router.route(try future.encoded())
        XCTAssertEqual(futureReply.error, SyncPlaybackErrorCode.unsupportedVersion.rawValue)
        XCTAssertTrue(executor.commands.isEmpty)
    }

    func testCorruptPayloadReturnsInvalidPayload() async {
        let executor = FakePlaybackExecutor()
        let router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { true },
            isEnabled: { true }
        )
        let reply = await router.route(Data("garbage".utf8))
        XCTAssertEqual(reply.error, SyncPlaybackErrorCode.invalidPayload.rawValue)
        XCTAssertNil(reply.requestID)
    }

    private func commandData(_ command: SyncPlaybackCommand, requestID: UInt64 = 1) throws -> Data {
        try SyncPlaybackCommand.envelope(for: command, requestID: requestID).encoded()
    }
}

// MARK: - 形状契约（源码扫描）

final class SyncPlaybackShapeContractTests: XCTestCase {
    func testNoNewPlaintextSocketOrListener() throws {
        let files = try productionSwiftFiles()
        let offending = files.filter { url in
            let source = try? String(contentsOf: url, encoding: .utf8)
            guard let source else { return false }
            let hasSocket = source.contains("NWListener(") || source.contains("NWConnection(")
            guard hasSocket else { return false }
            return !["SyncListener.swift", "SyncBrowser.swift"].contains(url.lastPathComponent)
        }
        XCTAssertEqual(offending.map(\.lastPathComponent), [])
    }

    func testCommandProcessingHasSingleEntry() throws {
        let files = try productionSwiftFiles()
        let entryFiles = try files.filter { url in
            let source = try String(contentsOf: url, encoding: .utf8)
            return source.contains("router.route(")
        }
        XCTAssertEqual(entryFiles.map(\.lastPathComponent), ["SyncPlaybackRemoteHost.swift"])
    }

    /// 2026-12-17 真机回归：同设备新会话让位（supersede）不得把遥控播放宿主 detachAll。
    /// 原实现 releaseWiringForSupersede 里调 remotePlayback.detachAll()，会把 handleSessionPhase(.ready)
    /// 刚给新会话挂上的宿主一并摘掉（且之后不再重挂）→ iPhone 仍显示已连接，但 playbackCommand 无人处理。
    func testSupersedeDoesNotDetachRemotePlaybackHosts() throws {
        let files = try productionSwiftFiles()
        let url = try XCTUnwrap(files.first { $0.lastPathComponent == "SyncHostCenter.swift" })
        let source = try String(contentsOf: url, encoding: .utf8)
        let body = try XCTUnwrap(releaseWiringForSupersedeBody(in: source))
        XCTAssertFalse(
            body.contains("remotePlayback"),
            "让位只拆曲库接线；遥控宿主按会话独立拆除（closed 定向 detach / stop detachAll）"
        )
        XCTAssertTrue(source.contains("remotePlayback.attach(to: session)"))
        XCTAssertTrue(source.contains("remotePlayback.detach(session: session)"))
    }

    private func releaseWiringForSupersedeBody(in source: String) -> String? {
        guard let start = source.range(of: "private func releaseWiringForSupersede() {") else { return nil }
        let remainder = source[start.upperBound...]
        guard let end = remainder.range(of: "\n    }\n") else { return nil }
        return String(remainder[..<end.lowerBound])
    }

    func testPlaybackEngineAdapterIsOnlyExecutor() throws {
        let files = try productionSwiftFiles()
        let conformers = try files.filter { url in
            let source = try String(contentsOf: url, encoding: .utf8)
            return source.contains(": SyncPlaybackCommandExecuting")
        }
        XCTAssertEqual(conformers.map(\.lastPathComponent), ["PlayerEnginePlaybackRemote.swift"])
    }

    private func productionSwiftFiles() throws -> [URL] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rootURL = root.appendingPathComponent("TingFi")
        let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: nil
        )
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }
        return files
    }
}

// MARK: - 替身

@MainActor
private final class FakePlaybackExecutor: SyncPlaybackCommandExecuting {
    var snapshot = SyncPlaybackState(
        currentTrack: SyncPlaybackTrack(stableID: "current", title: "Current", duration: 120),
        position: 30,
        isPlaying: true,
        volume: 0.5,
        queue: SyncPlaybackQueueWindow.make(
            items: [SyncPlaybackTrack(stableID: "current", title: "Current", duration: 120)],
            currentIndex: 0
        ),
        updatedAtMillis: 1
    )
    var executeResult: SyncPlaybackExecutionResult = .applied
    private(set) var commands: [SyncPlaybackCommand] = []
    private(set) var searched: [(query: String, limit: Int)] = []

    func makeSnapshot(maxQueueItems: Int, includeArtwork: Bool) async -> SyncPlaybackState {
        snapshot
    }

    func execute(_ command: SyncPlaybackCommand) async -> SyncPlaybackExecutionResult {
        commands.append(command)
        return executeResult
    }

    func search(query: String, limit: Int) -> [SyncPlaybackTrack] {
        searched.append((query, limit))
        return [SyncPlaybackTrack(stableID: "found", title: "Found")]
    }
}
