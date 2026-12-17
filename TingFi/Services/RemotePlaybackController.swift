//
//  RemotePlaybackController.swift
//  TingFi
//
//  T14（2026-12-11）iPhone → Mac 遥控播放控制器（iOS 专用）。
//
//  复用既有传输：优先借用 IOSPassiveSyncCenter 已就绪的会话（同一条加密连接，
//  不新开端口）；没有现成会话时才用 SyncBrowser 连接已配对 Mac。命令只经
//  SyncPeerSession.sendApplicationFrame(.playbackCommand) 发送。
//
//  断线策略：2.5s 重连一次，最多 5 次，上限后停在「未连接」，由用户手动重试
//  （不进死循环）。
//
//  只遥控：本端不播放、不写库；本机正在播放时的互斥提示在视图层处理。
//

// target: ios-only
#if os(iOS)
    import Foundation
    import Network
    import Observation

    @MainActor
    @Observable
    final class RemotePlaybackController {
        static let shared = RemotePlaybackController()

        enum ConnectionState: Equatable {
            case disconnected
            case connecting
            case connected(hostName: String)
            case retrying(attempt: Int)
        }

        static let maxReconnectAttempts = 5
        static let reconnectDelay: UInt64 = 2_500_000_000
        static let discoveryTimeout: TimeInterval = 10

        private(set) var state: ConnectionState = .disconnected {
            didSet {
                guard oldValue != state else { return }
                AppLog.info(.sync, "🎛️ remote playback state \(Self.describe(oldValue)) → \(Self.describe(state))")
            }
        }
        private(set) var pairedHosts: [PeerDevice] = []
        var selectedPeerID: String?
        private(set) var snapshot: SyncPlaybackState?
        private(set) var searchResults: [SyncPlaybackTrack] = []
        private(set) var searchResultQuery = ""
        private(set) var lastErrorKey: String?
        /// Mac 侧开关关闭（错误码 disabled）→ 视图显示明确提示。
        private(set) var remoteControlDisabledOnMac = false

        private let identityStore = SyncIdentityStore()
        private let deviceStore = DeviceStore()
        private var browser: SyncBrowser?
        private var session: SyncPeerSession?
        private var attachment: SyncSessionAttachment?
        private var ownsSession = false
        private var wantsConnection = false
        private var reconnectAttempt = 0
        private var reconnectTask: Task<Void, Never>?
        private var discoveryTask: Task<Void, Never>?
        private var revisionGate = SyncPlaybackRevisionGate()
        private var requestCounter: UInt64 = 0

        private static let selectedPeerDefaultsKey = "sync.remotePlayback.selectedPeerID.v1"

        init() {
            selectedPeerID = UserDefaults.standard.string(forKey: Self.selectedPeerDefaultsKey)
            reloadHosts()
        }

        // MARK: - 设备列表

        func reloadHosts() {
            pairedHosts = (try? SyncDeviceList.hosts(in: deviceStore.all())) ?? []
            if let selectedPeerID, !pairedHosts.contains(where: { $0.peerID == selectedPeerID }) {
                self.selectedPeerID = nil
            }
            if selectedPeerID == nil {
                selectedPeerID = pairedHosts.first?.peerID
            }
        }

        var selectedHost: PeerDevice? {
            pairedHosts.first { $0.peerID == selectedPeerID }
        }

        func select(peerID: String) {
            guard selectedPeerID != peerID else { return }
            selectedPeerID = peerID
            UserDefaults.standard.set(peerID, forKey: Self.selectedPeerDefaultsKey)
            if wantsConnection {
                connectSelected()
            }
        }

        // MARK: - 连接生命周期

        func start() {
            reloadHosts()
            if session != nil, case .connected = state { return }
            wantsConnection = true
            reconnectAttempt = 0
            guard selectedPeerID != nil else {
                state = .disconnected
                return
            }
            if adoptExistingSessionIfAvailable() { return }
            if case .connected = state { return }
            connectSelected()
        }

        /// 页面消失：只拆本页接线，不长期占用 Mac 的连接。
        func suspend() {
            wantsConnection = false
            cancelReconnect()
            cancelDiscovery()
            detachSession(cancel: ownsSession)
            state = .disconnected
        }

        func disconnect() {
            wantsConnection = false
            cancelReconnect()
            cancelDiscovery()
            detachSession(cancel: ownsSession)
            state = .disconnected
        }

        func retry() {
            reconnectAttempt = 0
            wantsConnection = true
            if adoptExistingSessionIfAvailable() { return }
            connectSelected()
        }

        /// 已有被动同步会话（同一条加密连接）时优先复用，避免 Mac 侧出现第二条会话。
        @discardableResult
        func adoptExistingSessionIfAvailable() -> Bool {
            guard session == nil else { return false }
            guard let existing = IOSPassiveSyncCenter.shared.session, existing.isReady else { return false }
            let peerID = existing.peerHelloValue?.deviceID
            if let selectedPeerID, let peerID, selectedPeerID != peerID { return false }
            attach(to: existing, ownsSession: false)
            return true
        }

        private func connectSelected() {
            cancelReconnect()
            cancelDiscovery()
            guard wantsConnection, let host = selectedHost else {
                state = .disconnected
                return
            }
            if adoptExistingSessionIfAvailable() { return }
            detachSession(cancel: ownsSession)
            guard let identity = try? identityStore.loadOrCreateIdentity() else {
                lastErrorKey = "remote_playback_error_generic"
                state = .disconnected
                return
            }
            let browser = SyncBrowser(localIdentity: identity, trustStore: deviceStore)
            browser.onResultsChanged = { [weak self] hosts in
                Task { @MainActor in
                    self?.connectIfPossible(hosts: hosts, device: host)
                }
            }
            browser.onBrowseFailure = { [weak self] _ in
                Task { @MainActor in self?.handleBrowseFailure() }
            }
            self.browser = browser
            state = .connecting
            browser.startBrowsing()
            discoveryTask?.cancel()
            discoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.discoveryTimeout * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard case .connecting = self.state else { return }
                self.handleBrowseFailure()
            }
        }

        private func connectIfPossible(hosts: [SyncDiscoveredHost], device: PeerDevice) {
            guard wantsConnection, session == nil, case .connecting = state else { return }
            guard let discovered = SyncConnectLogic.pickHost(from: hosts, qrHostName: device.displayName) else {
                return
            }
            cancelDiscovery()
            browser?.stopBrowsing()
            guard let browser else { return }
            var config = SyncSessionConfiguration()
            config.clientDisplayName = IOSPassiveSyncCenter.defaultClientName()
            let session = browser.connect(
                to: discovered.endpoint,
                expectedPeerDeviceID: device.peerID,
                candidate: nil,
                config: config
            )
            attach(to: session, ownsSession: true, hostName: device.displayName)
        }

        /// internal（非 private）仅供 `@testable import TingFi` 的 iOS 单测直接接线验证。
        func attach(to session: SyncPeerSession, ownsSession: Bool, hostName: String? = nil) {
            self.session = session
            self.ownsSession = ownsSession
            revisionGate = SyncPlaybackRevisionGate()
            attachment = SyncSessionAttachment(
                session: session,
                owner: self,
                onFrame: { [weak self] frame in
                    Task { @MainActor in self?.handle(frame) }
                },
                onClosed: { [weak self] _ in
                    Task { @MainActor in self?.handleDisconnect() }
                }
            )
            // 链式挂接阶段回调：SyncBrowser / IOSPassiveSyncCenter 已挂的 prior 必须继续收到。
            let priorState = session.onStateChange
            session.onStateChange = { [weak self] phase in
                Task { @MainActor in self?.handle(phase: phase) }
                priorState?(phase)
            }
            if session.isReady {
                handleReady(hostName: hostName)
            } else {
                state = .connecting
            }
        }

        private func handle(phase: SyncSessionPhase) {
            switch phase {
            case .ready:
                handleReady(hostName: nil)
            case .closed:
                handleDisconnect()
            default:
                break
            }
        }

        private func handleReady(hostName: String?) {
            cancelDiscovery()
            cancelReconnect()
            reconnectAttempt = 0
            let name = hostName
                ?? selectedHost.map { SyncDeviceList.displayName($0) }
                ?? "Mac"
            state = .connected(hostName: name)
            lastErrorKey = nil
            send(.hello)
        }

        private func handleDisconnect() {
            AppLog.info(.sync, "🎛️ remote playback disconnected (wantsConnection=\(wantsConnection))")
            if reconnectTask != nil { return }
            attachment?.detach()
            attachment = nil
            session = nil
            browser?.stopBrowsing()
            browser = nil
            state = .disconnected
            guard wantsConnection else { return }
            scheduleReconnect()
        }

        private func scheduleReconnect() {
            guard reconnectAttempt < Self.maxReconnectAttempts else {
                state = .disconnected
                return
            }
            reconnectAttempt += 1
            state = .retrying(attempt: reconnectAttempt)
            reconnectTask?.cancel()
            reconnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.reconnectDelay)
                guard !Task.isCancelled, let self, self.wantsConnection else { return }
                if self.adoptExistingSessionIfAvailable() { return }
                self.connectSelected()
            }
        }

        private func handleBrowseFailure() {
            guard wantsConnection else { return }
            detachSession(cancel: ownsSession)
            scheduleReconnect()
        }

        private func detachSession(cancel: Bool) {
            attachment?.detach()
            attachment = nil
            browser?.stopBrowsing()
            browser = nil
            if cancel {
                session?.cancel(reason: .userCancelled)
            }
            session = nil
            ownsSession = false
        }

        private func cancelReconnect() {
            reconnectTask?.cancel()
            reconnectTask = nil
        }

        private func cancelDiscovery() {
            discoveryTask?.cancel()
            discoveryTask = nil
        }

        // MARK: - 入站状态

        /// 入站应用帧分发；internal（非 private）仅供 `@testable import TingFi` 的
        /// iOS 单测直接投递状态帧验证封面合并（纯状态更新，不建连接）。
        func handle(_ frame: SyncFrame) {
            guard frame.type == .playbackState else { return }
            guard let envelope = SyncPlaybackStateEnvelope.decode(from: frame.payload) else {
                AppLog.warn(.sync, "🎛️ remote playback state decode failed")
                return
            }
            if let error = envelope.error {
                AppLog.warn(.sync, "🎛️ remote playback error received code=\(error)")
                apply(errorCode: error)
                return
            }
            remoteControlDisabledOnMac = false
            lastErrorKey = nil
            if let state = envelope.state {
                if revisionGate.accept(envelope.revision) {
                    AppLog.debug(.sync, "🎛️ remote playback state accepted revision=\(envelope.revision) playing=\(state.isPlaying)")
                    snapshot = state.preservingArtwork(from: snapshot)
                } else {
                    AppLog.debug(.sync, "🎛️ remote playback state rejected revision=\(envelope.revision) last=\(revisionGate.lastRevision)")
                }
            } else {
                AppLog.debug(.sync, "🎛️ remote playback ack received requestID=\(envelope.requestID ?? 0)")
            }
            if let results = envelope.searchResults {
                searchResults = results
                searchResultQuery = envelope.query ?? ""
            }
        }

        private func apply(errorCode: String) {
            let code = SyncPlaybackErrorCode(rawValue: errorCode)
            switch code {
            case .disabled:
                remoteControlDisabledOnMac = true
                lastErrorKey = "remote_playback_error_disabled"
            case .notPaired:
                lastErrorKey = "remote_playback_error_not_paired"
            case .notFound:
                lastErrorKey = "remote_playback_error_not_found"
            case .invalidArgument, .invalidPayload, .unknownCommand, .unsupportedVersion:
                lastErrorKey = "remote_playback_error_generic"
            case nil:
                lastErrorKey = "remote_playback_error_generic"
            }
        }

        // MARK: - 命令

        func toggle() { send(.toggle) }
        func play() { send(.play) }
        func pause() { send(.pause) }
        func next() { send(.next) }
        func previous() { send(.previous) }
        func seek(to seconds: Double) { send(.seek(seconds: seconds)) }
        func setVolume(_ volume: Double) { send(.setVolume(volume)) }
        func fetchQueue() { send(.fetchQueue) }

        func jumpToQueueIndex(_ index: Int) {
            guard index >= 0 else { return }
            send(.jumpToQueueIndex(index))
        }

        func playTrack(stableID: String, queueStableIDs: [String] = []) {
            guard !stableID.isEmpty else { return }
            let queue = SyncPlaybackQueuePlan.commandQueue(
                mainStableID: stableID,
                requested: queueStableIDs
            )
            send(.playTrack(stableID: stableID, queueStableIDs: queue))
        }

        func search(query: String) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            send(.searchLibrary(query: trimmed, limit: SyncPlaybackLimits.maxSearchLimit))
        }

        private func send(_ command: SyncPlaybackCommand) {
            guard let session else {
                AppLog.warn(.sync, "🎛️ remote playback send dropped: no session command=\(command.kind)")
                return
            }
            guard session.isReady else {
                AppLog.warn(.sync, "🎛️ remote playback send dropped: session not ready command=\(command.kind)")
                return
            }
            requestCounter &+= 1
            let envelope = SyncPlaybackCommand.envelope(for: command, requestID: requestCounter)
            do {
                let payload = try envelope.encoded()
                try session.sendApplicationFrame(type: .playbackCommand, payload: payload)
                AppLog.debug(.sync, "🎛️ remote playback sent command=\(command.kind) requestID=\(requestCounter)")
            } catch {
                AppLog.warn(.sync, "🎛️ remote playback send failed command=\(command.kind) error=\(error)")
            }
        }

        private static func describe(_ state: ConnectionState) -> String {
            switch state {
            case .disconnected: return "disconnected"
            case .connecting: return "connecting"
            case let .connected(hostName): return "connected(\(hostName))"
            case let .retrying(attempt): return "retrying(\(attempt))"
            }
        }
    }
#endif
