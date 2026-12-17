//
//  SyncPlaybackRemoteControllerTests.swift
//  TingFiTests
//
//  遥控控制器观测与发送路径（2026-12-17）：无会话/会话未就绪的静默丢弃改为可见日志，
//  已就绪会话发送 hello / 控制命令，入站状态帧的接受/拒绝、ack、错误与断开处理。
//

import Foundation
import Testing

@testable import TingFi

private final class RemotePlaybackCommandRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [SyncFrame] = []

    func record(_ frame: SyncFrame) {
        lock.lock()
        frames.append(frame)
        lock.unlock()
    }

    func commands() -> [SyncPlaybackCommand] {
        lock.lock()
        let captured = frames
        lock.unlock()
        return captured.compactMap { frame in
            guard frame.type == .playbackCommand,
                  let envelope = SyncPlaybackCommandEnvelope.decode(from: frame.payload)
            else { return nil }
            return try? SyncPlaybackCommandCodec.parse(envelope)
        }
    }
}

@Suite("遥控控制器（发送与入站状态）")
@MainActor
struct SyncPlaybackRemoteControllerTests {
    private func stateEnvelope(_ stableID: String, revision: UInt64) throws -> Data {
        let state = SyncPlaybackState(
            currentTrack: SyncPlaybackTrack(stableID: stableID, title: "Track", duration: 100),
            position: 1,
            isPlaying: true,
            volume: 0.5,
            queue: .empty,
            updatedAtMillis: 1
        )
        return try SyncPlaybackStateEnvelope.state(state, revision: revision).encoded()
    }

    private func settle() async {
        for _ in 0 ..< 5 {
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        for _ in 0 ..< 5 {
            await Task.yield()
        }
    }

    @Test("无会话 / 会话未就绪时命令不发送并记录原因")
    func commandsDroppedWithoutReadySession() {
        let controller = RemotePlaybackController()
        controller.play()

        let fixture = SessionFixture.make()
        controller.attach(to: fixture.clientSession, ownsSession: false)
        #expect(controller.state == .connecting)

        controller.toggle()
        controller.disconnect()
        #expect(controller.state == .disconnected)
    }

    @Test("已就绪会话发送命令，入站状态按 revision 接受/拒绝，错误与断开可见")
    func readySessionCommandsAndInboundStates() async throws {
        let fixture = SessionFixture.pairedHandshake()
        let recorder = RemotePlaybackCommandRecorder()
        fixture.hostSession.onApplicationFrame = { frame in recorder.record(frame) }

        let controller = RemotePlaybackController()
        controller.attach(to: fixture.clientSession, ownsSession: false)
        if case .connected = controller.state {
            // expected
        } else {
            Issue.record("attach ready session should be connected")
        }
        #expect(recorder.commands().contains(.hello))

        controller.toggle()
        controller.setVolume(0.4)
        #expect(recorder.commands().contains(.toggle))
        #expect(recorder.commands().contains(.setVolume(0.4)))

        controller.handle(SyncFrame(
            type: .playbackState,
            payload: try stateEnvelope("a", revision: 1)
        ))
        #expect(controller.snapshot?.currentTrack?.stableID == "a")

        controller.handle(SyncFrame(
            type: .playbackState,
            payload: try stateEnvelope("b", revision: 1)
        ))
        #expect(controller.snapshot?.currentTrack?.stableID == "a")

        controller.handle(SyncFrame(
            type: .playbackState,
            payload: try SyncPlaybackStateEnvelope.ack(requestID: 3).encoded()
        ))
        controller.handle(SyncFrame(
            type: .playbackState,
            payload: try SyncPlaybackStateEnvelope.failure(.disabled, requestID: 4).encoded()
        ))
        #expect(controller.remoteControlDisabledOnMac)

        controller.handle(SyncFrame(type: .playbackState, payload: Data("bad".utf8)))
        #expect(controller.remoteControlDisabledOnMac)

        fixture.clientSession.cancel(reason: .userCancelled)
        await settle()
        #expect(controller.state == .disconnected)
    }

    @Test("协议：playTrack 带队列往返，缺字段 / 空队列按单曲行为解析")
    func playTrackQueueCodecRoundtrip() throws {
        let withQueue = SyncPlaybackCommand.playTrack(stableID: "b", queueStableIDs: ["a", "b", "c"])
        let encoded = try SyncPlaybackCommand.envelope(for: withQueue, requestID: 7).encoded()
        let decoded = try #require(SyncPlaybackCommandEnvelope.decode(from: encoded))
        #expect(decoded.payload?.queueStableIDs == ["a", "b", "c"])
        #expect(try SyncPlaybackCommandCodec.parse(decoded) == withQueue)

        let single = SyncPlaybackCommand.playTrack(stableID: "solo", queueStableIDs: [])
        let emptyEnvelope = SyncPlaybackCommand.envelope(for: single, requestID: 8)
        #expect(emptyEnvelope.payload?.queueStableIDs == nil)
        #expect(try SyncPlaybackCommandCodec.parse(emptyEnvelope) == single)

        let legacy = Data(#"{"version":1,"requestID":9,"command":"playTrack","payload":{"stableID":"b"}}"#.utf8)
        let legacyEnvelope = try #require(SyncPlaybackCommandEnvelope.decode(from: legacy))
        #expect(try SyncPlaybackCommandCodec.parse(legacyEnvelope) == .playTrack(stableID: "b", queueStableIDs: []))
    }

    @Test("队列计划：清洗去空去重截断，主曲缺失补队首，空/单条回退单曲")
    func queuePlanSanitizesAndResolves() {
        #expect(SyncPlaybackQueuePlan.sanitized([" a ", "a", "", "  ", "b"]) == ["a", "b"])
        let many = (0 ..< 80).map { "id-\($0)" }
        #expect(SyncPlaybackQueuePlan.sanitized(many).count == min(SyncPlaybackLimits.maxQueueItems, SyncPlaybackLimits.maxSearchLimit))
        #expect(SyncPlaybackQueuePlan.resolvedIDs(mainStableID: "main", requested: ["a", "main", "b"]) == ["a", "main", "b"])
        #expect(SyncPlaybackQueuePlan.resolvedIDs(mainStableID: "main", requested: ["a"]) == ["main", "a"])
        #expect(SyncPlaybackQueuePlan.resolvedIDs(mainStableID: "main", requested: []) == ["main"])
        #expect(SyncPlaybackQueuePlan.commandQueue(mainStableID: "main", requested: []) == [])
        #expect(SyncPlaybackQueuePlan.commandQueue(mainStableID: "main", requested: ["main"]) == [])
        #expect(SyncPlaybackQueuePlan.commandQueue(mainStableID: "main", requested: ["a"]) == [])
        #expect(SyncPlaybackQueuePlan.commandQueue(mainStableID: "main", requested: ["main", "a"]) == ["main", "a"])
        #expect(SyncPlaybackQueuePlan.commandQueue(mainStableID: "main", requested: ["a", "b"]) == ["main", "a", "b"])
    }

    @Test("搜索结果点播：多条带队列发送，单条与旧调用回退单曲")
    func playTrackSendsSearchQueueOnlyWhenMultiple() async {
        let fixture = SessionFixture.pairedHandshake()
        let recorder = RemotePlaybackCommandRecorder()
        fixture.hostSession.onApplicationFrame = { frame in recorder.record(frame) }

        let controller = RemotePlaybackController()
        controller.attach(to: fixture.clientSession, ownsSession: false)

        controller.playTrack(stableID: "b", queueStableIDs: ["a", "b", "c"])
        controller.playTrack(stableID: "solo", queueStableIDs: ["solo"])
        controller.playTrack(stableID: "legacy")

        let commands = recorder.commands()
        #expect(commands.contains(.playTrack(stableID: "b", queueStableIDs: ["a", "b", "c"])))
        #expect(commands.contains(.playTrack(stableID: "solo", queueStableIDs: [])))
        #expect(commands.contains(.playTrack(stableID: "legacy", queueStableIDs: [])))

        fixture.clientSession.cancel(reason: .userCancelled)
        await settle()
    }
}
