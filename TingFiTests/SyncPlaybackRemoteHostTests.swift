//
//  SyncPlaybackRemoteHostTests.swift
//  TingFiTests
//
//  T14 真机回归（2026-12-17）：遥控宿主收到 playback_command 后执行并回发状态。
//  用真实双会话夹具（SessionFixture.pairedHandshake）走帧层：client 发命令 → host 链上处理
//  → executor 执行 → playbackState 回发。
//

import Foundation
import Testing

@testable import TingFi

@MainActor
private final class FakeRemotePlaybackExecutor: SyncPlaybackCommandExecuting {
    var snapshot = SyncPlaybackState(
        currentTrack: SyncPlaybackTrack(stableID: "current", title: "Current", duration: 120),
        position: 10,
        isPlaying: true,
        volume: 0.5,
        queue: .empty,
        updatedAtMillis: 1
    )
    private(set) var commands: [SyncPlaybackCommand] = []
    private(set) var snapshotCalls = 0

    func makeSnapshot(maxQueueItems: Int, includeArtwork: Bool) async -> SyncPlaybackState {
        snapshotCalls += 1
        return snapshot
    }

    func execute(_ command: SyncPlaybackCommand) async -> SyncPlaybackExecutionResult {
        commands.append(command)
        return .applied
    }

    func search(query: String, limit: Int) -> [SyncPlaybackTrack] {
        []
    }
}

private final class RemotePlaybackFrameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [SyncFrame] = []

    func record(_ frame: SyncFrame) {
        lock.lock()
        frames.append(frame)
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return frames.count
    }

    func envelopes() -> [SyncPlaybackStateEnvelope] {
        lock.lock()
        let captured = frames
        lock.unlock()
        return captured.compactMap { frame in
            frame.type == .playbackState
                ? SyncPlaybackStateEnvelope.decode(from: frame.payload)
                : nil
        }
    }
}

private final class RemotePlaybackFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) {
        stored = value
    }

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

@Suite("遥控宿主帧处理（同步真机回归）")
@MainActor
struct SyncPlaybackRemoteHostTests {
    private func commandData(_ command: SyncPlaybackCommand, requestID: UInt64) throws -> Data {
        try SyncPlaybackCommand.envelope(for: command, requestID: requestID).encoded()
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

    @Test("hello 订阅后 toggle 被路由执行，周期采样推送状态，关闭后拆除")
    func hostReceivesCommandsAndPublishesState() async throws {
        let fixture = SessionFixture.pairedHandshake()
        let executor = FakeRemotePlaybackExecutor()
        let recorder = RemotePlaybackFrameRecorder()
        fixture.clientSession.onApplicationFrame = { frame in recorder.record(frame) }

        let host = SyncPlaybackRemoteHost(
            session: fixture.hostSession,
            executor: executor,
            isEnabled: { true }
        )
        defer { host.stop() }

        try fixture.clientSession.sendApplicationFrame(
            type: .playbackCommand,
            payload: try commandData(.hello, requestID: 1)
        )
        await settle()
        #expect(recorder.envelopes().contains { $0.state != nil })

        try fixture.clientSession.sendApplicationFrame(
            type: .playbackCommand,
            payload: try commandData(.toggle, requestID: 2)
        )
        await settle()
        #expect(executor.commands == [.toggle])

        // 等一次 0.25s 采样 tick（授权日志 / 采样耗时日志 / 状态推送）
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(executor.snapshotCalls >= 1)

        fixture.clientSession.cancel(reason: .userCancelled)
        await settle()
    }

    @Test("开关关闭时拒绝命令，打开后 hello 订阅并恢复采样")
    func hostTracksAccessChanges() async throws {
        let fixture = SessionFixture.pairedHandshake()
        let executor = FakeRemotePlaybackExecutor()
        let enabled = RemotePlaybackFlag(false)
        let host = SyncPlaybackRemoteHost(
            session: fixture.hostSession,
            executor: executor,
            isEnabled: { enabled.value }
        )
        defer { host.stop() }

        try fixture.clientSession.sendApplicationFrame(
            type: .playbackCommand,
            payload: try commandData(.hello, requestID: 1)
        )
        await settle()
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(executor.snapshotCalls == 0)

        enabled.value = true
        try fixture.clientSession.sendApplicationFrame(
            type: .playbackCommand,
            payload: try commandData(.hello, requestID: 2)
        )
        await settle()
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(executor.snapshotCalls >= 1)
    }

    @Test("hello 在开关关闭时被拒后，打开开关即自动推送状态（无需重发 hello）")
    func hostPushesStateAfterAccessEnabledWithoutSecondHello() async throws {
        let fixture = SessionFixture.pairedHandshake()
        let executor = FakeRemotePlaybackExecutor()
        let enabled = RemotePlaybackFlag(false)
        let recorder = RemotePlaybackFrameRecorder()
        fixture.clientSession.onApplicationFrame = { frame in recorder.record(frame) }
        let host = SyncPlaybackRemoteHost(
            session: fixture.hostSession,
            executor: executor,
            isEnabled: { enabled.value }
        )
        defer { host.stop() }

        // 开关关闭：hello 被拒（disabled），保持未订阅可推送前的静默，不推状态。
        try fixture.clientSession.sendApplicationFrame(
            type: .playbackCommand,
            payload: try commandData(.hello, requestID: 1)
        )
        await settle()
        #expect(recorder.envelopes().contains { $0.error == SyncPlaybackErrorCode.disabled.rawValue })
        #expect(executor.snapshotCalls == 0)

        // 仍关闭时显式通知也不会推送。
        host.accessDidChange()
        await settle()
        #expect(recorder.envelopes().allSatisfy { $0.state == nil })
        #expect(executor.snapshotCalls == 0)

        // 打开开关后只靠 host.accessDidChange()（等价 Mac 开关 setter 的通知）即补推状态。
        enabled.value = true
        host.accessDidChange()
        await settle()
        #expect(recorder.envelopes().contains { $0.state != nil })
        #expect(executor.snapshotCalls >= 1)

        // 让打开状态的首次 tick 完成，避免在途推送干扰关闭断言。
        try await Task.sleep(nanoseconds: 300_000_000)

        // 再关闭后不推送（状态推送始终受授权守卫；跨一次 0.25s tick 也不推）。
        enabled.value = false
        host.accessDidChange()
        await settle()
        let disabledStateCount = recorder.envelopes().filter { $0.state != nil }.count
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(recorder.envelopes().filter { $0.state != nil }.count == disabledStateCount)
    }
}
