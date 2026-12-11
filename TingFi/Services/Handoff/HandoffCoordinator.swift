//
//  HandoffCoordinator.swift
//  TingFi
//
//  iPhone ↔ Mac 接力播放（T12）· 发布 / 接收的唯一编排点。
//
//  职责边界：
//    - 发布：播放页（或迷你窗）可见 + 开关开 + 有曲目且未停止时，维护一条
//      NSUserActivity（isEligibleForHandoff）。切歌 / 暂停 / seek 立即更新；
//      纯位置推进节流 ≥5s（不跟 0.25s 进度定时器同频写）。
//    - 接收：解析（HandoffResolver）→ 命中则播放并 seek 到位置；失败弹轻提示，
//      **不改队列**（任务包 C 口径）。
//    - 不碰既有跨端续播（syncPlaybackPositionEnabled / PlaybackPositionResumeSink）：
//      Handoff 只在用户主动接力时生效，不后台改队列或位置。
//
//  同机回环：载荷带 originDeviceId，与自身相同 → 忽略。
//

import Foundation
import Observation

#if os(iOS)
    import UIKit
#endif

/// 「哪个界面正在展示播放态」的令牌。非空 = 有可见界面（可发布）。
enum HandoffSurface: String, CaseIterable, Sendable {
    case iosMiniPlayer
    case iosPlayer
    case macPlayer
    case macMiniPlayer
}

@MainActor
@Observable
final class HandoffCoordinator {
    /// 组合根唯一实例（视图经环境注入，不直连）。
    static let shared = HandoffCoordinator()

    /// 接收失败时的轻提示（视图只读文案）。
    enum Notice: Equatable {
        case trackMissing(title: String, artist: String)

        var message: String {
            switch self {
            case let .trackMissing(title, artist):
                return "handoff_track_missing".localized(with: title, artist)
            }
        }
    }

    @ObservationIgnored private let player: PlayerEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var activity: NSUserActivity?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var surfaces: Set<HandoffSurface> = []
    @ObservationIgnored private var settingsEnabled = true
    @ObservationIgnored private var lastSettingsCheck: TimeInterval = 0
    @ObservationIgnored private var lastPublishAt: TimeInterval = 0
    @ObservationIgnored private var lastTrackId: String?
    @ObservationIgnored private var lastIsPlaying = false
    @ObservationIgnored private var lastSampleAt: TimeInterval = 0
    @ObservationIgnored private var lastSamplePosition: TimeInterval = 0
    @ObservationIgnored private var hashCache: [String: String] = [:]
    @ObservationIgnored private var hashInFlight: Set<String> = []
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    /// 当前轻提示（nil = 不显示）。视图按属性追踪。
    private(set) var notice: Notice?

    init(player: PlayerEngine = .shared, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
        settingsEnabled = DeleteSettings.load().handoffPlaybackEnabled
        lastSettingsCheck = Date().timeIntervalSince1970
    }

    // MARK: - 生命周期

    /// 启动 1s 采样定时器（幂等）。由两端组合根调用。
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 界面可见性登记（onAppear / onDisappear）。
    func setSurface(_ surface: HandoffSurface, visible: Bool) {
        if visible {
            surfaces.insert(surface)
        } else {
            surfaces.remove(surface)
        }
        tick()
    }

    // MARK: - 发布

    private func tick() {
        let now = Date().timeIntervalSince1970
        refreshSettingsIfNeeded(now: now)

        guard HandoffPolicy.shouldPublish(
            settingsEnabled: settingsEnabled,
            surfaceVisible: !surfaces.isEmpty,
            hasTrack: player.currentTrack != nil,
            isStopped: player.playbackState == .stopped
        ), let track = player.currentTrack else {
            invalidate()
            resetSamples()
            return
        }

        let position = player.playbackTime
        let expected = predictedPosition(now: now)
        let trackChanged = track.stableId != lastTrackId
        let playingChanged = player.isPlaying != lastIsPlaying
        let seeked = abs(position - expected) >= 1.5
        let due = now - lastPublishAt >= 5

        // 暂停后纯位置不再写；只有切歌 / 状态变化 / seek 才更新。
        let shouldWrite = trackChanged || playingChanged || seeked || (player.isPlaying && due)
        if shouldWrite {
            publish(track: track, position: position, now: now)
        }
        recordSample(position: position, now: now)
    }

    private func publish(track: Track, position: TimeInterval, now: TimeInterval) {
        let payload = HandoffPayload(
            stableId: track.stableId,
            contentHash: resolvedContentHash(for: track),
            title: track.title,
            artist: cachedArtistName(for: track),
            durationMs: track.durationMs,
            positionSeconds: HandoffPolicy.position(position, durationMs: track.durationMs),
            updatedAt: now,
            originDeviceId: HandoffDeviceIdentity.current(defaults: defaults)
        )
        guard let userInfo = payload.encodedUserInfo() else { return }

        let activity: NSUserActivity
        if let existing = self.activity {
            activity = existing
        } else {
            activity = NSUserActivity(activityType: HandoffPayload.activityType)
            activity.isEligibleForHandoff = true
            activity.becomeCurrent()
            self.activity = activity
        }
        activity.title = "handoff_now_playing_title".localized(with: track.displayTitle)
        activity.userInfo = userInfo
        activity.targetContentIdentifier = track.stableId
        activity.needsSave = true
        lastPublishAt = now
        lastTrackId = track.stableId
        lastIsPlaying = player.isPlaying
    }

    /// 停止播放 / 清空队列 / 离开播放界面 → 撤掉活动，别让对端看到空会话。
    private func invalidate() {
        guard activity != nil || lastTrackId != nil else { return }
        activity?.invalidate()
        activity = nil
        lastTrackId = nil
        lastPublishAt = 0
        lastIsPlaying = false
    }

    // MARK: - 接收

    /// 收到 Handoff（iOS SwiftUI scene / macOS AppDelegate 转发）。
    func handleIncoming(_ userActivity: NSUserActivity) {
        guard userActivity.activityType == HandoffPayload.activityType else { return }
        guard DeleteSettings.load().handoffPlaybackEnabled else { return }
        guard let payload = HandoffPayload.decode(userInfo: userActivity.userInfo) else {
            AppLog.warn(.general, "🤝 Handoff: ignore undecodable payload")
            return
        }
        guard !payload.isFromSameDevice(HandoffDeviceIdentity.current(defaults: defaults)) else {
            AppLog.info(.general, "🤝 Handoff: ignore loopback from this device")
            return
        }
        guard let sanitized = HandoffPolicy.sanitized(
            payload,
            now: Date().timeIntervalSince1970
        ) else {
            AppLog.info(.general, "🤝 Handoff: ignore stale/invalid payload")
            return
        }

        AppLog.info(.general, "🤝 Handoff: accepting \(payload.title) @ \(sanitized.positionSeconds)s")
        Task { @MainActor in
            let result = await HandoffLibraryLookup.makeResolver().resolve(sanitized)
            switch result {
            case let .resume(track, position):
                // 队列里有这首 → 保留原队列上下文；否则单曲播放（不伪造队列）。
                let queue = player.playbackQueue.contains(where: { $0.stableId == track.stableId })
                    ? player.playbackQueue
                    : [track]
                await player.playTrack(track, queue: queue)
                let target = HandoffPolicy.position(position, durationMs: track.durationMs)
                if target > 0, player.duration > 0 {
                    await player.seek(to: min(target, player.duration))
                }
                AppLog.info(.general, "🤝 Handoff: resumed \(track.title) @ \(target)s")
            case let .trackMissing(title, artist):
                show(.trackMissing(title: title, artist: artist))
                AppLog.info(.general, "🤝 Handoff: track missing \(title) — \(artist)")
            }
        }
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: - 采样 / 设置

    private func predictedPosition(now: TimeInterval) -> TimeInterval {
        guard lastSampleAt > 0 else { return player.playbackTime }
        let elapsed = lastIsPlaying ? max(0, now - lastSampleAt) : 0
        return lastSamplePosition + elapsed
    }

    private func recordSample(position: TimeInterval, now: TimeInterval) {
        lastSamplePosition = position
        lastSampleAt = now
        lastIsPlaying = player.isPlaying
    }

    private func resetSamples() {
        lastSampleAt = 0
        lastSamplePosition = 0
        lastIsPlaying = false
    }

    private func refreshSettingsIfNeeded(now: TimeInterval) {
        guard now - lastSettingsCheck >= 5 else { return }
        lastSettingsCheck = now
        settingsEnabled = DeleteSettings.load().handoffPlaybackEnabled
    }

    // MARK: - 曲目辅助

    private func resolvedContentHash(for track: Track) -> String? {
        if let hash = track.contentHash, !hash.isEmpty { return hash }
        if let cached = hashCache[track.stableId] { return cached }
        // 尚未指纹：后台算一次（只算一次），不阻塞发布（本轮 contentHash = nil）。
        guard !hashInFlight.contains(track.stableId) else { return nil }
        hashInFlight.insert(track.stableId)
        let stableId = track.stableId
        let path = track.path
        Task.detached(priority: .utility) { [weak self] in
            let hash = DatabaseManager.contentHashIfFilePresent(atPath: path)
            await MainActor.run {
                guard let self else { return }
                self.hashInFlight.remove(stableId)
                if let hash { self.hashCache[stableId] = hash }
            }
        }
        return nil
    }

    private func cachedArtistName(for track: Track) -> String {
        if let name = artistNameCache[track.stableId] { return name }
        let name = (try? LibraryReads.artistDisplayNames(forTrackStableIds: [track.stableId]))?[track.stableId] ?? ""
        artistNameCache[track.stableId] = name
        return name
    }

    @ObservationIgnored private var artistNameCache: [String: String] = [:]
}
