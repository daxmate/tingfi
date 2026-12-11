//
//  HandoffPayload.swift
//  TingFi
//
//  iPhone ↔ Mac 接力播放（T12）· **跨设备载荷与身份**（纯逻辑，无平台 UI）。
//
//  为什么需要 contentHash：
//    - `Track.stableId` 的不变量是 `SHA256(标准化 path)`（LibraryIndexer D5：
//      文件移动 = stableId 变更），**两端曲库根不同 ⇒ stableId 天然不同**，
//      只能当「本机身份」。
//    - `Track.contentHash`（文件内容 SHA-256）才是跨端歌曲身份（DatabaseModels /
//      M3-1 content_hash）。Handoff 载荷因此同时带 stableId（本机优先命中）与
//      contentHash（跨端命中的主键；尚未指纹时为空）。
//
//  版本与解码：userInfo 里只放一个 JSON Data（`userInfoKey`），字段演进靠 version；
//  任何损坏 / 缺字段 / 未知版本 → 返回 nil（接收侧只忽略，不崩）。
//
//  同机回环：每条载荷带 `originDeviceId`（本机 UserDefaults 一次性生成的 UUID）。
//  接收侧与自己相同 ⇒ 忽略（系统在极端情况下可能把 activity 回投本机）。
//

import Foundation

/// 接力播放的跨设备载荷（Codable，纯值类型）。
struct HandoffPayload: Codable, Equatable, Sendable {
    /// Handoff activity 类型。**全仓唯一字面量**（Info.plist 由契约测试核对）。
    static let activityType = "com.daxmate.tingfi.play"
    /// 载荷版本（结构不兼容时递增；接收侧只接受 currentVersion）。
    static let currentVersion = 1
    /// NSUserActivity.userInfo 里承载 JSON Data 的键。
    static let userInfoKey = "handoffPayload"

    var version: Int
    /// 发起端本机 stableId（另一端通常不同，仅作最快路径）。
    var stableId: String
    /// 文件内容 SHA-256（跨端身份主键）；尚未指纹 = nil。
    var contentHash: String?
    var title: String
    var artist: String
    var durationMs: Int?
    /// 发起端当前播放位置（秒；接收侧还会经 HandoffPolicy 夹取）。
    var positionSeconds: Double
    /// 发起端墙钟（epoch seconds；用于过期窗口判定）。
    var updatedAt: Double
    /// 发起端设备令牌（同机回环判定；老载荷可空）。
    var originDeviceId: String?

    init(
        version: Int = HandoffPayload.currentVersion,
        stableId: String,
        contentHash: String? = nil,
        title: String,
        artist: String,
        durationMs: Int? = nil,
        positionSeconds: Double,
        updatedAt: Double,
        originDeviceId: String? = nil
    ) {
        self.version = version
        self.stableId = stableId
        self.contentHash = contentHash
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
        self.positionSeconds = positionSeconds
        self.updatedAt = updatedAt
        self.originDeviceId = originDeviceId
    }

    /// 作为 NSUserActivity.userInfo 发布（编码失败 = nil，调用方不发布）。
    func encodedUserInfo() -> [AnyHashable: Any]? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return [Self.userInfoKey: data]
    }

    /// 从 userInfo 解码。损坏 / 缺字段 / 版本不符 → nil（绝不抛、绝不崩）。
    static func decode(userInfo: [AnyHashable: Any]?) -> HandoffPayload? {
        guard let raw = userInfo?[userInfoKey] else { return nil }
        let data: Data
        if let value = raw as? Data {
            data = value
        } else if let value = raw as? String, let utf8 = value.data(using: .utf8) {
            data = utf8
        } else {
            return nil
        }
        guard let payload = try? JSONDecoder().decode(HandoffPayload.self, from: data) else { return nil }
        guard payload.version == currentVersion else { return nil }
        // 空载荷直接拒绝：没有任何可用于解析的标识。
        guard !payload.stableId.isEmpty || !(payload.contentHash ?? "").isEmpty
            || !payload.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return payload
    }

    /// 是否由**本机**发起（同机回环 → 接收侧必须忽略）。
    func isFromSameDevice(_ deviceId: String) -> Bool {
        guard let originDeviceId, !originDeviceId.isEmpty else { return false }
        return originDeviceId == deviceId
    }
}

/// 本机 Handoff 设备令牌（与同步 Device ID 无关，只用于同机回环判定）。
///
/// 为什么不复用 `SyncIdentity`：那条链要求 Keychain 身份 + 配对状态；接力播放
/// 只需要「这台设备是不是我自己」，一次性 UUID 足够，也不碰同步语义。
enum HandoffDeviceIdentity {
    static let defaultsKey = "tingfi.handoff.deviceToken.v1"

    /// 读取（首次生成并落盘）。注入 UserDefaults 便于单测。
    static func current(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: defaultsKey), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: defaultsKey)
        return generated
    }
}
