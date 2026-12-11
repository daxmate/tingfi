//
//  HandoffPolicy.swift
//  TingFi
//
//  iPhone ↔ Mac 接力播放（T12）· **载荷合法性判定**（纯函数，无 IO）。
//
//  三条边界（任务包 B/C 口径）：
//    1. 位置夹取：0…duration；落在 duration-2s 之后视为「已听完」→ 归零重播，
//       避免对端从最后 2 秒起播、立刻触发下一首。
//    2. 过期窗口：updatedAt 超过 5 分钟不接力（用户早已不再听那首歌）。
//    3. 空载荷：没有任何可解析标识 → 拒绝。
//
//  只做判定，不改调用方状态；发布侧与接收侧共用同一套口径（一处实现）。
//

import Foundation

enum HandoffPolicy {
    /// 过期窗口（秒）：超过 5 分钟的载荷不再接力。
    static let maxAgeSeconds: TimeInterval = 300
    /// 距结尾不足该秒数 → 视为已听完（归零）。
    static let endToleranceSeconds: TimeInterval = 2

    /// 拒绝原因（测试断言用；生产只记日志）。
    enum Rejection: String, Equatable {
        case emptyPayload
        case expired
        case invalidPayload
    }

    /// 判定载荷是否可用于接力；nil = 通过。
    static func rejection(for payload: HandoffPayload, now: TimeInterval) -> Rejection? {
        let title = payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasIdentity = !payload.stableId.isEmpty
            || !(payload.contentHash ?? "").isEmpty
            || !title.isEmpty
        guard hasIdentity else { return .emptyPayload }
        guard payload.updatedAt.isFinite, payload.updatedAt > 0, now.isFinite else {
            return .invalidPayload
        }
        guard now - payload.updatedAt <= maxAgeSeconds else { return .expired }
        guard payload.positionSeconds.isFinite else { return .invalidPayload }
        return nil
    }

    /// 夹取后的位置：非法值归零；[0, duration]；距结尾 ≤2s 归零。
    ///
    /// duration 未知（nil / ≤0）时只保证非负——没有终点就无法判断「已听完」，
    /// 宁可从头附近续播，也不要凭空截断。
    static func position(_ raw: Double, durationMs: Int?) -> TimeInterval {
        guard raw.isFinite else { return 0 }
        let nonNegative = max(raw, 0)
        guard let durationMs, durationMs > 0 else { return nonNegative }
        let duration = TimeInterval(durationMs) / 1000
        guard nonNegative < duration - endToleranceSeconds else { return 0 }
        return min(nonNegative, duration)
    }

    /// 发布闸门：设置关 / 无可见界面 / 无曲目 / 已停止 → 不发布，并让已有 activity 失效。
    ///
    /// 独立成纯函数，测试可直接断言「关闭开关后发布函数早退」，不依赖 UI。
    static func shouldPublish(
        settingsEnabled: Bool,
        surfaceVisible: Bool,
        hasTrack: Bool,
        isStopped: Bool
    ) -> Bool {
        settingsEnabled && surfaceVisible && hasTrack && !isStopped
    }

    /// 应用全部判定：通过 → 返回夹取位置后的载荷；否则 nil。
    static func sanitized(_ payload: HandoffPayload, now: TimeInterval) -> HandoffPayload? {
        guard rejection(for: payload, now: now) == nil else { return nil }
        var result = payload
        result.positionSeconds = position(payload.positionSeconds, durationMs: payload.durationMs)
        return result
    }
}
