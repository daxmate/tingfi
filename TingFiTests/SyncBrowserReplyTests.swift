//
//  SyncBrowserReplyTests.swift
//  TingFiTests
//
//  覆盖率批次 A：SyncBrowser 的 DNS-SD 浏览回复处理（合并窗 / 去重 / 端点拼装）。
//
//  为什么需要：真机 2026-09-17 踩过两次 ——
//    1. DNS-SD 回调的 regtype 带尾点（`_tingfi-sync._tcp.`），照抄给
//       NWEndpoint.service(type:) 会拼出多一个点的类型，解析必失败；
//    2. DNS-SD 逐条投递且顺序不定，上层「拿到第一条就连接」会抢跑到一台
//       非同步主机（Mac 上的 web 端也广播同一服务类型），真正的桌面端永远排不到。
//  这两个缺陷都只在真实网络里出现，UI 与编译期完全看不出来 —— 合并窗与端点
//  拼装必须由单测锁住。0.3s 窗是固定值，测试用轮询等待。
//
//  handleBrowseReply 由 fileprivate 改为 internal（唯一生产改动，1 个词）。
//
// target: ios-only
//
import Foundation
import Network
import Testing

@testable import TingFi

/// 回调记录器：DNS-SD 发布在 SyncBrowser 的私有串行队列上，必须加锁。
private final class BrowseResultsRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [[SyncDiscoveredHost]] = []

    func record(_ hosts: [SyncDiscoveredHost]) {
        lock.lock()
        snapshots.append(hosts)
        lock.unlock()
    }

    var all: [[SyncDiscoveredHost]] { lock.lock(); defer { lock.unlock() }; return snapshots }
    var count: Int { all.count }
    var isEmpty: Bool { all.isEmpty }
    var latestNames: [String] { all.last?.map(\.name) ?? [] }
}

struct SyncBrowserReplyTests {
    // MARK: - Fixture

    private func makeBrowser(_ recorder: BrowseResultsRecorder) -> SyncBrowser {
        let browser = SyncBrowser(
            localIdentity: SyncIdentity.generate(),
            trustStore: MemoryTrustStore()
        )
        // 未调用 startBrowsing：不发真实 mDNS，只驱动回复处理。
        browser.onResultsChanged = { hosts in recorder.record(hosts) }
        return browser
    }

    /// 按 DNS-SD 回调形状投递一条回复；nil 参数用于覆盖「字段缺失」。
    private func deliver(
        _ browser: SyncBrowser,
        flags: DNSServiceFlags,
        errorCode: DNSServiceErrorType = 0,
        name: String?,
        type: String? = "_tingfi-sync._tcp.",
        domain: String? = "local."
    ) {
        let call: (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { n, t, d in
            browser.handleBrowseReply(
                flags: flags,
                errorCode: errorCode,
                serviceName: n,
                regtype: t,
                replyDomain: d
            )
        }
        switch (name, type, domain) {
        case let (name?, type?, domain?):
            name.withCString { n in type.withCString { t in domain.withCString { d in call(n, t, d) } } }
        case let (name?, type?, nil):
            name.withCString { n in type.withCString { t in call(n, t, nil) } }
        case let (name?, nil, _):
            name.withCString { n in call(n, nil, nil) }
        default:
            call(nil, nil, nil)
        }
    }

    // MARK: - 合并窗

    @Test("合并窗：0.3s 内的多条增量只通知一次，且按名字排序")
    func burstIsCoalescedIntoOneCallback() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        deliver(browser, flags: kDNSServiceFlagsAdd, name: "b-mac")
        deliver(browser, flags: kDNSServiceFlagsAdd, name: "a-iphone")

        try await Task.sleep(for: .milliseconds(450))
        // 挡的是：逐条通知 → 上层按「第一条结果」抢跑到 b-mac（2026-09-17 真机缺陷）。
        #expect(recorder.count == 1, "一个窗口只允许一次通知")
        #expect(recorder.latestNames == ["a-iphone", "b-mac"], "结果必须排序后再交付")
    }

    @Test("合并窗：窗口外的后续变化会再通知一次（累积结果）")
    func laterChangeNotifiesAgain() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        deliver(browser, flags: kDNSServiceFlagsAdd, name: "a-mac")
        try await Task.sleep(for: .milliseconds(450))
        #expect(recorder.count == 1)

        deliver(browser, flags: kDNSServiceFlagsAdd, name: "b-mac")
        try await Task.sleep(for: .milliseconds(450))
        // 挡的是：窗口只生效一次（后续新增主机 UI 永远看不到）。
        #expect(recorder.count == 2)
        #expect(recorder.latestNames == ["a-mac", "b-mac"])
    }

    @Test("去重：同一服务名重复通告只保留一条（多接口回调）")
    func duplicateAdvertisementIsDeduplicated() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        deliver(browser, flags: kDNSServiceFlagsAdd, name: "same-host")
        deliver(browser, flags: kDNSServiceFlagsAdd, name: "same-host")

        try await Task.sleep(for: .milliseconds(450))
        // 挡的是：按回调次数累积 → 列表里同一台机器出现两次，用户点哪个都可能连同一台。
        #expect(recorder.count == 1)
        #expect(recorder.latestNames == ["same-host"])
    }

    @Test("移除：非 Add 标志删掉该主机并重新通知")
    func removeReplyDropsHost() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        deliver(browser, flags: kDNSServiceFlagsAdd, name: "gone-host")
        try await Task.sleep(for: .milliseconds(450))

        deliver(browser, flags: 0, name: "gone-host")
        try await Task.sleep(for: .milliseconds(450))
        // 挡的是：把 remove 也当 add → 已下线的主机永远留在列表里。
        #expect(recorder.count == 2)
        #expect(recorder.latestNames.isEmpty)
    }

    // MARK: - 无效回复

    @Test("错误码：非 0 回复被丢弃，不影响发现集")
    func errorReplyIsIgnored() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        deliver(browser, flags: kDNSServiceFlagsAdd, errorCode: -65_537, name: "broken")
        deliver(browser, flags: kDNSServiceFlagsAdd, name: "good")

        try await Task.sleep(for: .milliseconds(450))
        // 挡的是：把错误回复当正常结果（服务名可能是垃圾字节）塞进列表。
        #expect(recorder.count == 1)
        #expect(recorder.latestNames == ["good"])
    }

    @Test("字段缺失：serviceName / regtype / replyDomain 为空时直接忽略")
    func missingPointersAreIgnored() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        deliver(browser, flags: kDNSServiceFlagsAdd, name: nil)
        deliver(browser, flags: kDNSServiceFlagsAdd, name: "no-type", type: nil)
        deliver(browser, flags: kDNSServiceFlagsAdd, name: "no-domain", domain: nil)

        try await Task.sleep(for: .milliseconds(450))
        // 挡的是：nil 参数被强解、或半条记录进发现集（endpoint 拼不出来）。
        #expect(recorder.isEmpty)
    }

    // MARK: - 端点拼装

    @Test("端点：类型固定为不带尾点的服务类型，域来自回调")
    func endpointUsesBonjourTypeWithoutTrailingDot() async throws {
        let recorder = BrowseResultsRecorder()
        let browser = makeBrowser(recorder)

        // DNS-SD 回调给的是带尾点的 regtype —— 我们绝不能再把它交给 NWEndpoint。
        deliver(browser, flags: kDNSServiceFlagsAdd, name: "mac", type: "_tingfi-sync._tcp.", domain: "local.")
        try await Task.sleep(for: .milliseconds(450))

        let host = try #require(recorder.all.last?.first)
        #expect(host.name == "mac")
        guard case let .service(name, type, domain, _) = host.endpoint else {
            Issue.record("endpoint 必须是 .service，实际 \(host.endpoint)")
            return
        }
        // 挡的是 2026-09-17 的真机缺陷：多一个尾点 → 连接解析必失败（列表能看见、点了没反应）。
        #expect(name == "mac")
        #expect(type == "_tingfi-sync._tcp")
        #expect(!type.hasSuffix("."), "NWEndpoint 的服务类型不带尾点")
        #expect(domain == "local.")
    }
}
