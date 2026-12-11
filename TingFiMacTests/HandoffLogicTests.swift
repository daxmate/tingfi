//
//  HandoffLogicTests.swift
//  TingFiMacTests
//
//  T12 接力播放：纯逻辑 + 形状契约。
//  - 载荷编解码 / 损坏 / 缺字段 / 版本不符
//  - 解析优先级（stableId → contentHash → 标题艺人）、归一化（繁简 / 多艺人）
//  - 位置 clamp、过期窗口、空载荷、同机回环、设置闸门
//  - 形状：activityType 字面量唯一、两端 Info.plist 声明、发布/接收点存在、
//    双端可见性登记、关闭开关时发布早退
//

import Foundation
import Testing

// TingFiMacTests 直接编译所需生产源码（不链接 App target）⇒ 无 @testable import。

@Suite(.serialized)
struct HandoffLogicTests {
    static let now: TimeInterval = 1_800_000_000

    init() {
        // 测试注入：不读 OpenCC 资源；只折叠「倫 → 伦」用于繁简用例。
        RecommendationScriptFolding.setInjection { text in
            String(text.map { $0 == "倫" ? "伦" : $0 })
        }
    }

    // MARK: - Payload

    private func makePayload(
        stableId: String = "stable-local",
        contentHash: String? = "hash-1",
        title: String = "晴天",
        artist: String = "周杰伦",
        durationMs: Int? = 200_000,
        position: Double = 42,
        updatedAt: Double = Self.now,
        origin: String? = "device-a"
    ) -> HandoffPayload {
        HandoffPayload(
            stableId: stableId,
            contentHash: contentHash,
            title: title,
            artist: artist,
            durationMs: durationMs,
            positionSeconds: position,
            updatedAt: updatedAt,
            originDeviceId: origin
        )
    }

    @Test("载荷 JSON 往返字段不丢")
    func payloadRoundTrip() throws {
        let original = makePayload()
        let userInfo = try #require(original.encodedUserInfo())
        let decoded = try #require(HandoffPayload.decode(userInfo: userInfo))
        #expect(decoded == original)
    }

    @Test("损坏 / 缺字段 / 版本不符 / 空 userInfo → nil（不崩）")
    func payloadDecodeFailures() throws {
        #expect(HandoffPayload.decode(userInfo: nil) == nil)
        #expect(HandoffPayload.decode(userInfo: [:]) == nil)
        #expect(HandoffPayload.decode(userInfo: [
            HandoffPayload.userInfoKey: Data("not-json".utf8),
        ]) == nil)

        // 缺 title（Codable 非可选字段）→ nil
        let missingTitle = #"{"version":1,"stableId":"s","title":null,"artist":"a","positionSeconds":1,"updatedAt":1}"#
        #expect(HandoffPayload.decode(userInfo: [
            HandoffPayload.userInfoKey: Data(missingTitle.utf8),
        ]) == nil)

        // 未知版本 → nil
        let future = #"{"version":99,"stableId":"s","title":"t","artist":"a","positionSeconds":1,"updatedAt":1}"#
        #expect(HandoffPayload.decode(userInfo: [
            HandoffPayload.userInfoKey: Data(future.utf8),
        ]) == nil)

        // 空载荷（无 stableId / contentHash / title）→ nil
        let empty = #"{"version":1,"stableId":"","title":"","artist":"","positionSeconds":0,"updatedAt":1}"#
        #expect(HandoffPayload.decode(userInfo: [
            HandoffPayload.userInfoKey: Data(empty.utf8),
        ]) == nil)
    }

    @Test("同机回环判定")
    func loopbackIgnored() {
        #expect(makePayload(origin: "me").isFromSameDevice("me"))
        #expect(!makePayload(origin: "me").isFromSameDevice("other"))
        #expect(!makePayload(origin: nil).isFromSameDevice("me"))
    }

    // MARK: - Policy

    @Test("位置 clamp：负数归零、正常保留、结尾 2s 内归零")
    func positionClamp() {
        #expect(HandoffPolicy.position(-5, durationMs: 200_000) == 0)
        #expect(HandoffPolicy.position(100, durationMs: 200_000) == 100)
        #expect(HandoffPolicy.position(198.5, durationMs: 200_000) == 0)
        #expect(HandoffPolicy.position(999, durationMs: 200_000) == 0)
        #expect(HandoffPolicy.position(.nan, durationMs: 200_000) == 0)
        #expect(HandoffPolicy.position(120, durationMs: nil) == 120)
        #expect(HandoffPolicy.position(-1, durationMs: nil) == 0)
    }

    @Test("过期窗口：5 分钟内可接力，超过拒绝")
    func expiryWindow() {
        let fresh = makePayload(updatedAt: Self.now - 299)
        let stale = makePayload(updatedAt: Self.now - 301)
        #expect(HandoffPolicy.rejection(for: fresh, now: Self.now) == nil)
        #expect(HandoffPolicy.rejection(for: stale, now: Self.now) == .expired)
        #expect(HandoffPolicy.sanitized(stale, now: Self.now) == nil)
    }

    @Test("空载荷拒绝")
    func emptyPayloadRejected() {
        let empty = HandoffPayload(stableId: "", contentHash: nil, title: "  ", artist: "", positionSeconds: 1, updatedAt: Self.now)
        #expect(HandoffPolicy.rejection(for: empty, now: Self.now) == .emptyPayload)
    }

    @Test("发布闸门：关闭设置 / 无界面 / 无曲目 / 已停止 → 不发布")
    func publishGate() {
        #expect(HandoffPolicy.shouldPublish(settingsEnabled: true, surfaceVisible: true, hasTrack: true, isStopped: false))
        #expect(!HandoffPolicy.shouldPublish(settingsEnabled: false, surfaceVisible: true, hasTrack: true, isStopped: false))
        #expect(!HandoffPolicy.shouldPublish(settingsEnabled: true, surfaceVisible: false, hasTrack: true, isStopped: false))
        #expect(!HandoffPolicy.shouldPublish(settingsEnabled: true, surfaceVisible: true, hasTrack: false, isStopped: false))
        #expect(!HandoffPolicy.shouldPublish(settingsEnabled: true, surfaceVisible: true, hasTrack: true, isStopped: true))
    }

    // MARK: - Resolver

    private func candidate(stableId: String, title: String, artist: String, hash: String? = "hash-1") -> HandoffCandidate {
        var track = MacTestSupport.makeTrack(stableId: stableId, title: title)
        track.contentHash = hash
        track.durationMs = 200_000
        return HandoffCandidate(track: track, artistName: artist)
    }

    private actor CallLog {
        private(set) var calls: [String] = []
        func add(_ name: String) { calls.append(name) }
        func snapshot() -> [String] { calls }
    }

    @Test("优先级：stableId 命中 → 不查 contentHash / 标题")
    func resolverStableIdFirst() async throws {
        let log = CallLog()
        let hit = candidate(stableId: "stable-local", title: "晴天", artist: "周杰伦")
        let resolver = HandoffResolver(
            byStableId: { _ in await log.add("stableId"); return hit },
            byContentHash: { _ in await log.add("contentHash"); return [] },
            byTitleArtist: { _, _ in await log.add("title"); return [] }
        )
        let result = await resolver.resolve(makePayload())
        #expect(result == .resume(track: hit.track, positionSeconds: 42))
        let calls = await log.snapshot()
        #expect(calls == ["stableId"])
    }

    @Test("优先级：stableId 未命中 → contentHash 命中即停")
    func resolverContentHashSecond() async throws {
        let log = CallLog()
        let hit = candidate(stableId: "stable-other", title: "晴天", artist: "周杰伦")
        let resolver = HandoffResolver(
            byStableId: { _ in await log.add("stableId"); return nil },
            byContentHash: { _ in await log.add("contentHash"); return [hit] },
            byTitleArtist: { _, _ in await log.add("title"); return [] }
        )
        let result = await resolver.resolve(makePayload())
        #expect(result == .resume(track: hit.track, positionSeconds: 42))
        let calls = await log.snapshot()
        #expect(calls == ["stableId", "contentHash"])
    }

    @Test("优先级：前两级未命中 → 标题艺人（繁简 + 多艺人归一化）")
    func resolverTitleArtistFallback() async throws {
        let log = CallLog()
        // 端上繁体 + 多艺人；本机简体 + 只存其中一个艺人
        let hit = candidate(stableId: "stable-local-2", title: "晴天", artist: "周杰伦")
        let resolver = HandoffResolver(
            byStableId: { _ in await log.add("stableId"); return nil },
            byContentHash: { _ in await log.add("contentHash"); return [] },
            byTitleArtist: { _, _ in await log.add("title"); return [hit] }
        )
        let payload = makePayload(stableId: "different", contentHash: "missing", title: "晴天", artist: "周杰倫 & 五月天")
        let result = await resolver.resolve(payload)
        #expect(result == .resume(track: hit.track, positionSeconds: 42))
        let calls = await log.snapshot()
        #expect(calls == ["stableId", "contentHash", "title"])
    }

    @Test("全部未命中 → trackMissing（不改队列、不崩）")
    func resolverMissing() async {
        let resolver = HandoffResolver(
            byStableId: { _ in nil },
            byContentHash: { _ in [] },
            byTitleArtist: { _, _ in [] }
        )
        let result = await resolver.resolve(makePayload())
        #expect(result == .trackMissing(title: "晴天", artist: "周杰伦"))
    }

    @Test("contentHash 命中多首时用标题/艺人挑最优")
    func resolverHashPicksBestTitleMatch() async {
        let wrong = candidate(stableId: "dup-a", title: "别的歌", artist: "别人")
        let right = candidate(stableId: "dup-b", title: "晴天", artist: "周杰伦")
        let resolver = HandoffResolver(
            byStableId: { _ in nil },
            byContentHash: { _ in [wrong, right] },
            byTitleArtist: { _, _ in [] }
        )
        let result = await resolver.resolve(makePayload())
        #expect(result == .resume(track: right.track, positionSeconds: 42))
    }

    // MARK: - 形状契约

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func swiftFiles(under relativePath: String) -> [URL] {
        let root = Self.repoRoot.appendingPathComponent(relativePath)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    @Test("activityType 字面量在 Swift 源码里只有一处")
    func activityTypeSingleSource() {
        let needle = "\"\(HandoffPayload.activityType)\""
        var hits: [String] = []
        for file in swiftFiles(under: "TingFi") {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            if text.contains(needle) { hits.append(file.lastPathComponent) }
        }
        #expect(hits == ["HandoffPayload.swift"], "activityType 字面量必须只在 HandoffPayload.swift：\(hits)")
    }

    @Test("两端 Info.plist 都声明 NSUserActivityTypes")
    func activityTypesDeclaredInBothPlists() throws {
        for plist in ["TingFi/Info.plist", "TingFiMac-Info.plist"] {
            let text = try source(plist)
            #expect(text.contains("<string>\(HandoffPayload.activityType)</string>"), "\(plist) 缺 NSUserActivityTypes 声明")
        }
    }

    @Test("发布点与接收点都存在（双端）")
    func publishAndReceivePointsExist() throws {
        let coordinator = try source("TingFi/Services/Handoff/HandoffCoordinator.swift")
        #expect(coordinator.contains(".becomeCurrent()"))
        #expect(coordinator.contains("HandoffPayload.activityType"))

        let iosRoot = try source("TingFi/TingFiApp.swift")
        #expect(iosRoot.contains(".onContinueUserActivity(HandoffPayload.activityType)"))

        // macOS 接收点在 MacAppDelegate 扩展（TingFiMacApp.swift 已到 600 行预算上限）
        let macReceive = try source("TingFi/Mac/MacHandoffReceive.swift")
        #expect(macReceive.contains("continue userActivity: NSUserActivity"))

        // 双端可见性登记
        let iosMini = try source("TingFi/Views/Player/PlayerOverlays.swift")
        #expect(iosMini.contains(".handoffSurface(.iosMiniPlayer"))
        let iosPlayer = try source("TingFi/Views/Player/PlayerView.swift")
        #expect(iosPlayer.contains(".handoffSurface(.iosPlayer"))
        let macPlayer = try source("TingFi/Mac/MacPlayerView.swift")
        #expect(macPlayer.contains(".handoffSurface(.macPlayer"))
        let macMini = try source("TingFi/Mac/MacMiniPlayerCard.swift")
        #expect(macMini.contains(".handoffSurface(.macMiniPlayer"))
    }

    @Test("关闭开关时发布函数早退 + 接收侧先查开关")
    func settingsGateWired() throws {
        let coordinator = try source("TingFi/Services/Handoff/HandoffCoordinator.swift")
        #expect(coordinator.contains("HandoffPolicy.shouldPublish"))
        #expect(coordinator.contains("handoffPlaybackEnabled"))
        #expect(!HandoffPolicy.shouldPublish(settingsEnabled: false, surfaceVisible: true, hasTrack: true, isStopped: false))
    }
}
