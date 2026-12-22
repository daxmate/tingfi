//
//  WebDAVDownloadCacheTests.swift
//  TingFiMacTests
//
//  网络曲库 T1 一期 · 下载 / 缓存 / 设置纯逻辑与 IO 防回归（2026-12-11）。
//
//  TingFiMacTests 直接编译所需生产源码（不链接 App target）⇒ 无 @testable import。
//  覆盖：
//  ① 缓存路径哈希稳定 / host-port 隔离 / .part 不参与命中
//  ② LRU 淘汰顺序（含离线保留跳过、上限边界）
//  ③ 并发闸门（同 key 单流 + 全局上限）
//  ④ 设置编码不含密码；校验（http 必须显式允许）；Keychain 保存/读取/删除（内存 mock）
//  ⑤ 断点续传请求头（Range / If-Range）、Content-Length 不符拒绝、重试、401 分类
//  ⑥ 形状：远程播放仍走 PlayerEngine.playTrack，不另起第二套解码路由
//

import Foundation
import os
import Testing

// MARK: - 测试支撑

/// 内存 Keychain（测试 service 隔离，**不碰真实 Keychain**）。
struct WebDAVTestKeychain: SyncKeychainStoring {
    private let box = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    func loadData(service: String, account: String) throws -> Data? {
        box.withLock { $0[Self.key(service, account)] }
    }

    func saveData(_ data: Data, service: String, account: String) throws {
        box.withLock { $0[Self.key(service, account)] = data }
    }

    func deleteData(service: String, account: String) throws {
        _ = box.withLock { $0.removeValue(forKey: Self.key(service, account)) }
    }

    private static func key(_ service: String, _ account: String) -> String {
        "\(service)|\(account)"
    }
}

/// 可脚本化的 URLProtocol mock（独立于 iOS 测试包的同名类）。
final class WebDAVDownloadMockProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    static let handler = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    static let requests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    static func reset(_ newHandler: Handler?) {
        handler.withLock { $0 = newHandler }
        requests.withLock { $0 = [] }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebDAVDownloadMockProtocol.self]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    static func httpResponse(
        _ request: URLRequest,
        status: Int,
        headers: [String: String],
        body: Data
    ) -> (HTTPURLResponse, Data) {
        var fields = headers
        if fields["Content-Length"] == nil {
            fields["Content-Length"] = "\(body.count)"
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: fields
        )!
        return (response, body)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentRequest = request
        WebDAVDownloadMockProtocol.requests.withLock { $0.append(currentRequest) }
        guard let handler = WebDAVDownloadMockProtocol.handler.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeTempRoot() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("webdav-tests-\(UUID().uuidString)", isDirectory: true)
}

private let testBaseURL = URL(string: "https://nas.local:5006/dav/")!
private let testLastModified = Date(timeIntervalSince1970: 1_765_353_600)

private func makeDownloader(
    cache: WebDAVCacheStore,
    session: URLSession,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in }
) throws -> WebDAVDownloader {
    try WebDAVDownloader(
        config: WebDAVConfig(baseURL: testBaseURL, username: "alice"),
        password: "s3cret",
        session: session,
        cache: cache,
        gate: WebDAVDownloadGate(limit: 3),
        sleep: sleep
    )
}

private func entry(name: String, size: Int64?) -> WebDAVEntry {
    WebDAVEntry(
        href: "/dav/music/\(name)",
        displayName: name,
        isDirectory: false,
        contentLength: size,
        lastModified: testLastModified,
        contentType: "audio/mpeg"
    )
}

// MARK: - ① 缓存路径

@Suite("WebDAV 缓存路径")
struct WebDAVCachePathTests {
    @Test("同一 base + 路径 → 同一文件名；host/port 分目录")
    func keyIsStableAndScoped() {
        let first = WebDAVCacheLayout.relativePath(baseURL: testBaseURL, remotePath: "music/a.mp3")
        let second = WebDAVCacheLayout.relativePath(baseURL: testBaseURL, remotePath: "/music/a.mp3/")
        #expect(first == second)
        #expect(first.hasPrefix("nas.local-5006/"))
        #expect(first.hasSuffix(".mp3"))
        #expect(first.split(separator: "/").count == 2)

        let otherHost = URL(string: "https://other.local:5006/dav/")!
        #expect(WebDAVCacheLayout.relativePath(baseURL: otherHost, remotePath: "music/a.mp3") != first)

        let otherPort = URL(string: "https://nas.local:5007/dav/")!
        #expect(WebDAVCacheLayout.relativePath(baseURL: otherPort, remotePath: "music/a.mp3") != first)
    }

    @Test("扩展名小写；无扩展名不带点")
    func extensionNormalization() {
        let upper = WebDAVCacheLayout.relativePath(baseURL: testBaseURL, remotePath: "A.FLAC")
        #expect(upper.hasSuffix(".flac"))
        let none = WebDAVCacheLayout.relativePath(baseURL: testBaseURL, remotePath: "README")
        #expect(!(none as NSString).lastPathComponent.contains("."))
    }

    @Test(".part 不参与命中")
    func partialIsNotAHit() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let (part, _) = try await cache.prepare(baseURL: testBaseURL, remotePath: "music/partial.mp3")
        try Data(repeating: 0x41, count: 16).write(to: part)
        let cached = await cache.cachedURL(baseURL: testBaseURL, remotePath: "music/partial.mp3")
        #expect(cached == nil)
    }

    @Test("默认端口按 scheme 补全")
    func defaultPorts() {
        #expect(WebDAVCacheLayout.hostComponent(baseURL: URL(string: "https://h/dav")!) == "h-443")
        #expect(WebDAVCacheLayout.hostComponent(baseURL: URL(string: "http://h/dav")!) == "h-80")
    }
}

// MARK: - ② LRU

@Suite("WebDAV LRU 淘汰")
struct WebDAVLRUTests {
    private func record(size: Int64, at seconds: TimeInterval, offline: Bool = false) -> WebDAVCacheRecord {
        WebDAVCacheRecord(size: size, lastAccess: seconds, offlineRetained: offline)
    }

    @Test("未超上限不淘汰；恰好等于上限也不淘汰")
    func boundary() {
        let records = ["a": record(size: 100, at: 1), "b": record(size: 100, at: 2)]
        #expect(WebDAVLRUPlanner.evictionKeys(records: records, limit: 200).isEmpty)
        #expect(WebDAVLRUPlanner.evictionKeys(records: records, limit: 199) == ["a"])
    }

    @Test("按最后访问时间从旧到新淘汰，直到回到上限内")
    func evictsOldestFirst() {
        let records = [
            "old": record(size: 100, at: 10),
            "mid": record(size: 100, at: 20),
            "new": record(size: 100, at: 30),
        ]
        #expect(WebDAVLRUPlanner.evictionKeys(records: records, limit: 250) == ["old"])
        #expect(WebDAVLRUPlanner.evictionKeys(records: records, limit: 150) == ["old", "mid"])
    }

    @Test("离线保留永不淘汰；只剩不可淘汰项时停止")
    func offlineNeverEvicted() {
        let records = [
            "offline": record(size: 500, at: 1, offline: true),
            "old": record(size: 100, at: 10),
        ]
        #expect(WebDAVLRUPlanner.evictionKeys(records: records, limit: 400) == ["old"])
        // 只剩离线保留项时停止（超限也无法再淘汰）
        let onlyOffline = ["offline": record(size: 500, at: 1, offline: true)]
        #expect(WebDAVLRUPlanner.evictionKeys(records: onlyOffline, limit: 100).isEmpty)
    }

    @Test("正在下载的受保护项跳过")
    func protectedSkipped() {
        let records = [
            "downloading": record(size: 300, at: 1),
            "old": record(size: 300, at: 2),
        ]
        #expect(
            WebDAVLRUPlanner.evictionKeys(records: records, limit: 300, protecting: ["downloading"]) == ["old"]
        )
    }
}

// MARK: - ③ 并发闸门

@Suite("WebDAV 并发闸门")
struct WebDAVGateTests {
    @Test("同一 key 单流 + 全局上限")
    func stateRules() {
        var state = WebDAVGateState(limit: 2)
        let firstA = state.acquire("a")
        #expect(firstA)
        let secondA = state.acquire("a")
        #expect(!secondA)
        let firstB = state.acquire("b")
        #expect(firstB)
        let firstC = state.acquire("c")
        #expect(!firstC)
        state.release("a")
        let retryC = state.acquire("c")
        #expect(retryC)
    }
}

// MARK: - ④ 设置 / 凭据

@Suite("WebDAV 设置与凭据")
struct WebDAVSettingsTests {
    @Test("设置编码产物不含密码字段（密码只进 Keychain）")
    func settingsPayloadHasNoPassword() throws {
        let defaults = try #require(UserDefaults(suiteName: "webdav-tests-\(UUID().uuidString)"))
        let store = WebDAVSettingsStore(defaults: defaults)
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "https://nas.local/dav",
            username: "alice"
        )
        try store.save(WebDAVSettings(servers: [server], cacheLimitBytes: 2_000_000_000, offlineRetain: true))
        let payload = try #require(store.encodedPayload())
        let text = try #require(String(bytes: payload, encoding: .utf8))
        #expect(!text.lowercased().contains("password"))
        #expect(!text.contains("s3cret"))
        #expect(text.contains("alice"))
    }

    @Test("缺字段解码安全：上限回退 2GB、离线保留 false")
    func decodesLegacyPayload() throws {
        let data = Data(#"{"servers":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(WebDAVSettings.self, from: data)
        #expect(decoded.cacheLimitBytes == WebDAVSettings.defaultCacheLimitBytes)
        #expect(!decoded.offlineRetain)
        #expect(decoded.servers.isEmpty)
    }

    @Test("音乐目录 rootPath：旧 JSON 缺字段默认空、校验拒绝非法、与入库根目录分开")
    func musicRootPath() throws {
        let legacy = Data(#"{"id":"11111111-1111-1111-1111-111111111111","displayName":"NAS","serverURL":"https://nas.local/dav","username":"a"}"#.utf8)
        let decoded = try JSONDecoder().decode(WebDAVServer.self, from: legacy)
        #expect(decoded.rootPath.isEmpty)
        #expect(decoded.libraryRootPath.isEmpty)

        var server = WebDAVServer(displayName: "NAS", serverURL: "https://nas.local/dav", username: "a")
        #expect(WebDAVSettingsValidator.validate(server) == nil)
        server.rootPath = "Parent/musics"
        server.libraryRootPath = "music"
        #expect(server.rootPath == "Parent/musics")
        #expect(WebDAVSettingsValidator.validate(server) == nil)
        server.rootPath = "a/../b"
        #expect(WebDAVSettingsValidator.validate(server) == .invalidRootPath)

        let roundTrip = try JSONDecoder().decode(WebDAVServer.self, from: try JSONEncoder().encode(server))
        #expect(roundTrip.rootPath == "a/../b")
    }

    @Test("http 必须显式允许；https 直接通过")
    func validatesInsecureHTTP() {
        let insecure = WebDAVServer(displayName: "NAS", serverURL: "http://nas.local/dav", username: "a")
        #expect(WebDAVSettingsValidator.validate(insecure) == .insecureHTTPNotAllowed)
        var allowed = insecure
        allowed.allowInsecureHTTP = true
        #expect(WebDAVSettingsValidator.validate(allowed) == nil)

        let secure = WebDAVServer(displayName: "NAS", serverURL: "https://nas.local/dav", username: "a")
        #expect(WebDAVSettingsValidator.validate(secure) == nil)
    }

    @Test("Keychain 保存 / 读取 / 删除（内存 mock，不碰真实凭据）")
    func credentialRoundTrip() throws {
        let keychain = WebDAVTestKeychain()
        let store = WebDAVCredentialStore(keychain: keychain)
        let id = UUID()
        let other = UUID()

        try store.savePassword("s3cret", for: id)
        #expect(try store.loadPassword(for: id) == "s3cret")
        #expect(try store.loadPassword(for: other) == nil)

        try store.deletePassword(for: id)
        #expect(try store.loadPassword(for: id) == nil)
        // 幂等：再删一次不抛
        try store.deletePassword(for: id)
    }
}

// MARK: - ⑤ 断点续传 / 完整性 / 重试

@Suite("WebDAV 下载器", .serialized)
struct WebDAVDownloaderTests {
    @Test("纯逻辑：Range / If-Range / 期望长度 / 重试退避")
    func planningRules() {
        #expect(WebDAVDownloadPlan.rangeHeader(existingBytes: 0) == nil)
        #expect(WebDAVDownloadPlan.rangeHeader(existingBytes: 100) == "bytes=100-")
        #expect(
            WebDAVDownloadPlan.ifRangeHeader(lastModified: testLastModified)
                == "Wed, 10 Dec 2025 08:00:00 GMT"
        )
        #expect(
            WebDAVDownloadPlan.expectedTotalBytes(status: 206, contentLength: 50, existingBytes: 100) == 150
        )
        #expect(
            WebDAVDownloadPlan.expectedTotalBytes(status: 200, contentLength: 150, existingBytes: 100) == 150
        )
        #expect(WebDAVDownloadPlan.shouldRestart(status: 200, existingBytes: 100))
        #expect(!WebDAVDownloadPlan.shouldRestart(status: 206, existingBytes: 100))
        #expect(WebDAVDownloadPlan.contentRangeStart("bytes 100-199/200") == 100)
        #expect(WebDAVDownloadPlan.retryDelay(afterAttempt: 0) == 0.5)
        #expect(WebDAVDownloadPlan.retryDelay(afterAttempt: 1) == 1.0)
    }

    @Test("Range 续传：100 字节 .part + 206 剩余 50 字节 → 150 字节完整文件")
    func resumesFromPartial() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let (part, _) = try await cache.prepare(baseURL: testBaseURL, remotePath: "music/a.mp3")
        try Data(repeating: 0x41, count: 100).write(to: part)

        let session = WebDAVDownloadMockProtocol.makeSession()
        WebDAVDownloadMockProtocol.reset { request in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=100-")
            #expect(
                request.value(forHTTPHeaderField: "If-Range") == "Wed, 10 Dec 2025 08:00:00 GMT"
            )
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
            return WebDAVDownloadMockProtocol.httpResponse(
                request,
                status: 206,
                headers: ["Content-Range": "bytes 100-149/150"],
                body: Data(repeating: 0x42, count: 50)
            )
        }
        let downloader = try makeDownloader(cache: cache, session: session)
        let url = try await downloader.download(
            entry: entry(name: "a.mp3", size: 150),
            remotePath: "music/a.mp3",
            offlineRetained: false
        ) { _, _ in }
        let downloaded = try Data(contentsOf: url)
        #expect(downloaded == Data(repeating: 0x41, count: 100) + Data(repeating: 0x42, count: 50))
        #expect(!FileManager.default.fileExists(atPath: part.path))
        let cached = await cache.cachedURL(baseURL: testBaseURL, remotePath: "music/a.mp3")
        #expect(cached == url)
    }

    @Test("Content-Length 不符：保留 .part、不改名、报 incomplete")
    func rejectsIncompleteDownload() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let session = WebDAVDownloadMockProtocol.makeSession()
        WebDAVDownloadMockProtocol.reset { request in
            WebDAVDownloadMockProtocol.httpResponse(
                request,
                status: 200,
                headers: ["Content-Length": "100"],
                body: Data(repeating: 0x41, count: 40)
            )
        }
        let downloader = try makeDownloader(cache: cache, session: session)
        do {
            _ = try await downloader.download(
                entry: entry(name: "b.mp3", size: 100),
                remotePath: "music/b.mp3",
                offlineRetained: false
            ) { _, _ in }
            Issue.record("半截文件不应通过")
        } catch let error as WebDAVDownloadError {
            #expect(error == .incomplete(expected: 100, actual: 40))
        }
        let cached = await cache.cachedURL(baseURL: testBaseURL, remotePath: "music/b.mp3")
        #expect(cached == nil)
    }

    @Test("超时重试 1 次后成功（退避 0.5s，可注入）")
    func retriesOnce() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let delays = OSAllocatedUnfairLock<[TimeInterval]>(initialState: [])
        let session = WebDAVDownloadMockProtocol.makeSession()
        WebDAVDownloadMockProtocol.reset { request in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            if attempt == 1 {
                throw URLError(.timedOut)
            }
            return WebDAVDownloadMockProtocol.httpResponse(
                request,
                status: 200,
                headers: [:],
                body: Data("abcd".utf8)
            )
        }
        let downloader = try makeDownloader(cache: cache, session: session) { seconds in
            delays.withLock { $0.append(seconds) }
        }
        let url = try await downloader.download(
            entry: entry(name: "c.mp3", size: 4),
            remotePath: "music/c.mp3",
            offlineRetained: false
        ) { _, _ in }
        let downloaded = try Data(contentsOf: url)
        #expect(downloaded == Data("abcd".utf8))
        #expect(attempts.withLock { $0 } == 2)
        #expect(delays.withLock { $0 } == [0.5])
    }

    @Test("401 → unauthorized（不重试）")
    func mapsUnauthorized() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let session = WebDAVDownloadMockProtocol.makeSession()
        WebDAVDownloadMockProtocol.reset { request in
            attempts.withLock { $0 += 1 }
            return WebDAVDownloadMockProtocol.httpResponse(
                request,
                status: 401,
                headers: [:],
                body: Data()
            )
        }
        let downloader = try makeDownloader(cache: cache, session: session)
        do {
            _ = try await downloader.download(
                entry: entry(name: "d.mp3", size: 4),
                remotePath: "music/d.mp3",
                offlineRetained: false
            ) { _, _ in }
            Issue.record("401 不应成功")
        } catch let error as WebDAVDownloadError {
            #expect(error == .unauthorized)
        }
        #expect(attempts.withLock { $0 } == 1)
    }
}

// MARK: - ⑥ 形状契约：路由唯一入口

@Suite("WebDAV 播放路由契约")
struct WebDAVPlaybackContractTests {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    @Test("远程播放只经 PlayerEngine.playTrack；不另起解码路由")
    func playbackUsesExistingRoute() throws {
        let bridge = codeOnly(try source("TingFi/Services/WebDAV/WebDAVBrowserModel.swift"))
        #expect(bridge.contains("engine.playTrack(selected, queue: queue)"))
        for forbidden in ["AVAudioFile", "AVPlayer", "SFBAudioEngine", "PlaybackSourceRoute"] {
            #expect(!bridge.contains(forbidden), "远程播放层不应出现 \(forbidden)")
        }

        let engine = codeOnly(try source("TingFi/Services/PlayerEngine+PlaybackControl.swift"))
        #expect(engine.contains("PlaybackSourceRoute.route(for: url)"))
    }

    /// 去掉行注释 / 块注释（字符串原样保留；用于形状扫描）。
    private func codeOnly(_ source: String) -> String {
        var output = ""
        var inBlock = false
        for rawLine in source.components(separatedBy: .newlines) {
            var line = rawLine
            if inBlock {
                guard let end = line.range(of: "*/") else { continue }
                line = String(line[end.upperBound...])
                inBlock = false
            }
            if let start = line.range(of: "/*") {
                line = String(line[..<start.lowerBound])
                if !rawLine.contains("*/") { inBlock = true }
            }
            if let comment = line.range(of: "//") {
                line = String(line[..<comment.lowerBound])
            }
            output += line + "\n"
        }
        return output
    }
}
