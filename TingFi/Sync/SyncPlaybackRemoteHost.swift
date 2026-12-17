//
//  SyncPlaybackRemoteHost.swift
//  TingFi
//
//  T14（2026-12-11）Mac 侧「iPhone 遥控播放」宿主（responder）。
//
//  职责：
//  - 只在**已配对且已加密 ready** 的会话上收 playback_command；未就绪/未加密直接丢弃。
//  - 授权判定统一走 SyncPlaybackAccessPolicy（未配对 → not_paired；开关关闭 → disabled）。
//  - 命令执行只经 SyncPlaybackCommandRouter → SyncPlaybackCommandExecuting；
//    本文件不直接改数据库、不另建播放控制实现。
//  - 状态推送：hello 后订阅；播放中每 1s 一次；暂停/切歌/seek/音量/队列变化
//    由 0.25s 采样发现后立即补推；revision 单调递增；无播放推空态。
//
//  线程：会话回调在 NW 队列 → 一律 Task 跳主线程；状态推送也从主线程发出。
//  挂接走 SyncSessionAttachment（分发链），本实例释放只静默自己。
//

import Foundation

@MainActor
final class SyncPlaybackRemoteHost {
    /// 播放中固定推送间隔（任务口径 1s）。
    static let playingPushInterval: TimeInterval = 1.0
    /// 变化采样间隔（暂停/切歌/seek/音量变化的发现延迟上限）。
    static let sampleInterval: TimeInterval = 0.25
    /// 位置跳变阈值（秒）：超过视为 seek，而不是正常播放推进。
    static let seekJumpThreshold: TimeInterval = 1.0

    private let session: SyncPeerSession
    private let router: SyncPlaybackCommandRouter
    private let executor: any SyncPlaybackCommandExecuting
    private var attachment: SyncSessionAttachment?
    private var ticker: Task<Void, Never>?
    private var subscribed = false
    private var isPublishing = false
    private var lastPublishedAt = Date.distantPast
    private var lastTickAt = Date()
    private var lastSignature = ""
    private var lastPosition: Double = 0
    private var lastArtworkStableID: String?
    /// 上次观测到的授权状态（nil = 尚未观测）——只在变化时落一行日志（诊断）。
    private var lastAccessAllowed: Bool?

    init(
        session: SyncPeerSession,
        executor: any SyncPlaybackCommandExecuting,
        isEnabled: @escaping @Sendable () -> Bool
    ) {
        self.session = session
        self.executor = executor
        let peerID = session.peerHelloValue?.deviceID ?? ""
        let trustStore = session.trustStore
        let paired = !peerID.isEmpty && ((try? trustStore.peerPublicKey(deviceID: peerID)) ?? nil) != nil
        router = SyncPlaybackCommandRouter(
            executor: executor,
            isPaired: { paired },
            isEnabled: isEnabled
        )
        attachment = SyncSessionAttachment(
            session: session,
            owner: self,
            onFrame: { [weak self] frame in
                Task { @MainActor in self?.handle(frame) }
            },
            onClosed: { [weak self] _ in
                AppLog.info(.sync, "🎛️ playback host session closed")
                Task { @MainActor in self?.stop() }
            }
        )
        startTicker()
    }

    /// 拆除接线与推送循环（幂等）。
    func stop() {
        ticker?.cancel()
        ticker = nil
        attachment?.detach()
        attachment = nil
        subscribed = false
    }

    // MARK: - 入站命令

    private func handle(_ frame: SyncFrame) {
        guard frame.type == .playbackCommand else { return }
        guard session.isReady, session.sendCipher != nil else {
            AppLog.warn(.sync, "🎛️ playback command dropped: session not ready/encrypted")
            return
        }
        let envelope = SyncPlaybackCommandEnvelope.decode(from: frame.payload)
        let commandName = envelope?.command ?? "-"
        AppLog.info(.sync, "🎛️ playback command received command=\(commandName) requestID=\(envelope?.requestID ?? 0)")
        Task { @MainActor in
            let startedAt = Date()
            let reply = await router.route(frame.payload)
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            send(reply)
            if commandName == "hello" {
                // hello 即使因开关关闭被拒也要记住订阅意图：开关打开后由 accessDidChange 立即补推状态，
                // 无需 iPhone 退出重进。未授权期间 tick/publishCurrentState 的 access 守卫不会推送。
                subscribed = true
            }
            if reply.error != nil {
                AppLog.info(.sync, "🎛️ playback command rejected command=\(commandName) code=\(reply.error ?? "-") elapsedMs=\(elapsedMs)")
                if commandName == "hello" {
                    AppLog.info(.sync, "🎛️ playback host subscribed (access pending)")
                }
                return
            }
            AppLog.debug(.sync, "🎛️ playback command handled command=\(commandName) elapsedMs=\(elapsedMs)")
            if commandName == "hello" {
                AppLog.info(.sync, "🎛️ playback host subscribed")
            }
            if let command = SyncPlaybackCommandEnvelope.decode(from: frame.payload)
                .flatMap({ try? SyncPlaybackCommandCodec.parse($0) }),
               command.mutatesPlayback {
                await publishCurrentState(fullArtwork: false)
            }
        }
    }

    // MARK: - 状态推送

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.sampleInterval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    private func tick() async {
        guard subscribed, session.isReady else { return }
        let allowed = router.access == .allowed
        if lastAccessAllowed != allowed {
            lastAccessAllowed = allowed
            AppLog.info(.sync, "🎛️ playback host access allowed=\(allowed)")
        }
        guard allowed else { return }
        guard !isPublishing else { return }
        let sampleStartedAt = Date()
        let snapshot = await executor.makeSnapshot(
            maxQueueItems: SyncPlaybackLimits.maxQueueItems,
            includeArtwork: true
        )
        let sampleMs = Int(Date().timeIntervalSince(sampleStartedAt) * 1000)
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTickAt)
        lastTickAt = now
        let expected = lastPosition + (snapshot.isPlaying ? elapsed : 0)
        let jumped = snapshot.isPlaying && abs(snapshot.position - expected) > Self.seekJumpThreshold
        let signature = Self.signature(snapshot)
        let changed = lastSignature.isEmpty || signature != lastSignature || jumped
        let due = snapshot.isPlaying && now.timeIntervalSince(lastPublishedAt) >= Self.playingPushInterval
        let artworkChanged = snapshot.currentTrack?.stableID != lastArtworkStableID
        lastPosition = snapshot.position

        let shouldPublish = changed || due
        AppLog.debug(.sync, "🎛️ playback tick sampleMs=\(sampleMs) publish=\(shouldPublish) playing=\(snapshot.isPlaying)")
        if shouldPublish {
            await publish(snapshot, keepArtwork: artworkChanged)
        }
    }

    /// 授权开关变化通知（主线程）：已 hello 且授权已打开时立即补推一次当前状态，不等 0.25s 采样 tick。
    /// 关闭时主动补推没有意义（守卫直接返回）；tick 期间的推送也始终受 access 守卫保护。
    func accessDidChange() {
        guard subscribed, session.isReady, router.access == .allowed else { return }
        Task { @MainActor [weak self] in
            await self?.publishCurrentState(fullArtwork: true)
        }
    }

    private func publishCurrentState(fullArtwork: Bool) async {
        guard subscribed, session.isReady, router.access == .allowed, !isPublishing else { return }
        let snapshot = await executor.makeSnapshot(
            maxQueueItems: SyncPlaybackLimits.maxQueueItems,
            includeArtwork: fullArtwork
        )
        await publish(snapshot, keepArtwork: fullArtwork)
    }

    private func publish(_ snapshot: SyncPlaybackState, keepArtwork: Bool) async {
        guard !isPublishing else { return }
        isPublishing = true
        defer { isPublishing = false }

        var state = snapshot
        if !keepArtwork,
           let stableID = state.currentTrack?.stableID,
           stableID == lastArtworkStableID {
            state.currentTrack?.artworkJPEG = nil
        }
        let envelope = router.stateEnvelope(state)
        send(envelope)
        notePublished(envelope)
    }

    private func notePublished(_ envelope: SyncPlaybackStateEnvelope) {
        guard let state = envelope.state else { return }
        lastPublishedAt = Date()
        lastTickAt = lastPublishedAt
        lastPosition = state.position
        lastSignature = Self.signature(state)
        if let track = state.currentTrack, track.artworkJPEG != nil {
            lastArtworkStableID = track.stableID
        }
    }

    private func send(_ envelope: SyncPlaybackStateEnvelope) {
        guard session.isReady, session.sendCipher != nil else {
            AppLog.warn(.sync, "🎛️ playback state dropped: session not ready/encrypted requestID=\(envelope.requestID ?? 0)")
            return
        }
        guard let payload = try? envelope.encoded() else {
            AppLog.warn(.sync, "🎛️ playback state encode failed")
            return
        }
        do {
            try session.sendApplicationFrame(type: .playbackState, payload: payload)
            AppLog.debug(.sync, "🎛️ playback state sent revision=\(envelope.revision) requestID=\(envelope.requestID ?? 0)")
        } catch {
            AppLog.warn(.sync, "🎛️ playback state send failed: \(error)")
        }
    }

    /// 变化判据：曲目 / 播放态 / 队列 / 音量。位置由 seek 跳变另行判定。
    private static func signature(_ state: SyncPlaybackState) -> String {
        let track = state.currentTrack?.stableID ?? "-"
        let firstQueue = state.queue.items.first?.stableID ?? "-"
        return "\(track)|\(state.isPlaying)|\(String(format: "%.2f", state.volume))"
            + "|\(state.queue.currentIndex.map(String.init) ?? "-")"
            + "|\(state.queue.total)|\(firstQueue)"
    }
}
