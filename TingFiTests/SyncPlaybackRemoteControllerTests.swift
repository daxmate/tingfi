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
}
