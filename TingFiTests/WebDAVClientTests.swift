//
//  WebDAVClientTests.swift
//  TingFiTests
//
//  网络曲库一期 A 段 · WebDAV 底座防回归（2026-12-10）：
//  ① multistatus 纯解析（无网络）：标准响应 / 中文空格 # % / collection vs file /
//     缺 content-length / 畸形 XML / 空 multistatus
//  ② 路径规则：base 规范化、join、href→relative、非法 URL、非 http scheme
//  ③ 音频过滤：大小写扩展名、无扩展名、目录不参与（白名单唯一事实源 = LibraryAudioFormats）
//  ④ 传输错误映射（URLProtocol stub）：401 / 403 / 404 / 5xx / 超时 / 取消
//
//  断言只锚行为（错误类型、字段值、请求行/头），不锚文案措辞（二期 i18n）。
//

import Foundation
import Testing

@testable import TingFi

// MARK: - ① multistatus 解析

struct WebDAVMultistatusParsingTests {
    private func parse(_ xml: String) throws -> [WebDAVEntry] {
        try WebDAVMultistatusParser.parse(Data(xml.utf8))
    }

    @Test("标准 multistatus：目录 + 文件字段齐全")
    func parsesStandardMultistatus() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/music/</d:href>
            <d:propstat>
              <d:prop>
                <d:displayname>music</d:displayname>
                <d:resourcetype><d:collection/></d:resourcetype>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/music/song.mp3</d:href>
            <d:propstat>
              <d:prop>
                <d:displayname>song.mp3</d:displayname>
                <d:resourcetype/>
                <d:getcontentlength>1048576</d:getcontentlength>
                <d:getlastmodified>Wed, 10 Dec 2025 08:00:00 GMT</d:getlastmodified>
                <d:getcontenttype>audio/mpeg</d:getcontenttype>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
        </d:multistatus>
        """
        let entries = try parse(xml)
        #expect(entries.count == 2)

        let directory = try #require(entries.first)
        #expect(directory.displayName == "music")
        #expect(directory.isDirectory)
        #expect(directory.href == "/dav/music/")
        #expect(directory.contentLength == nil)

        let file = try #require(entries.last)
        #expect(file.displayName == "song.mp3")
        #expect(!file.isDirectory)
        #expect(file.contentLength == 1_048_576)
        #expect(file.contentType == "audio/mpeg")
        #expect(file.lastModified?.timeIntervalSince1970 == 1_765_353_600) // 2025-12-10T08:00:00Z
    }

    @Test("中文 / 空格 / # / % 文件名：displayname 原样，缺 displayname 时用 href 解码兜底")
    func parsesSpecialCharacterNames() throws {
        let xml = """
        <multistatus xmlns="DAV:">
          <response>
            <href>/dav/%E9%9F%B3%E4%B9%90/%E4%B8%93%E8%BE%91%2001/a%231%25.mp3</href>
            <propstat>
              <prop><resourcetype/><getcontentlength>10</getcontentlength></prop>
              <status>HTTP/1.1 200 OK</status>
            </propstat>
          </response>
          <response>
            <href>/dav/music/%E4%B8%AD%E6%96%87%20%E6%AD%8C%E6%9B%B2.flac</href>
            <propstat>
              <prop><displayname>中文 歌曲.flac</displayname><resourcetype/></prop>
              <status>HTTP/1.1 200 OK</status>
            </propstat>
          </response>
        </multistatus>
        """
        let entries = try parse(xml)
        #expect(entries.count == 2)
        #expect(entries[0].displayName == "a#1%.mp3") // 缺 displayname → href 末段解码
        #expect(entries[0].href == "/dav/%E9%9F%B3%E4%B9%90/%E4%B8%93%E8%BE%91%2001/a%231%25.mp3")
        #expect(entries[1].displayName == "中文 歌曲.flac")
    }

    @Test("collection vs file：resourcetype 含 collection 才是目录")
    func distinguishesCollectionFromFile() throws {
        let xml = """
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/folder.mp3/</d:href>
            <d:propstat><d:prop>
              <d:displayname>folder.mp3</d:displayname>
              <d:resourcetype><d:collection/></d:resourcetype>
            </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/plain.mp3</d:href>
            <d:propstat><d:prop>
              <d:displayname>plain.mp3</d:displayname>
              <d:resourcetype/>
            </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let entries = try parse(xml)
        #expect(entries[0].isDirectory)
        #expect(!entries[1].isDirectory)
    }

    @Test("缺 content-length / getlastmodified / getcontenttype → nil，不臆造 0")
    func missingOptionalPropertiesStayNil() throws {
        let xml = """
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/a.flac</d:href>
            <d:propstat><d:prop><d:resourcetype/></d:prop>
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let entry = try #require(try parse(xml).first)
        #expect(entry.contentLength == nil)
        #expect(entry.lastModified == nil)
        #expect(entry.contentType == nil)
    }

    @Test("空 multistatus（无 response）→ 空数组")
    func emptyMultistatusYieldsEmptyArray() throws {
        #expect(try parse("<?xml version=\"1.0\"?><d:multistatus xmlns:d=\"DAV:\"/>").isEmpty)
    }

    @Test("畸形 XML → parse 错误（不静默返回空）")
    func malformedXMLThrowsParseError() {
        #expect(throws: WebDAVError.parse) {
            try parse("<d:multistatus><d:response><d:href>/dav/a.mp3</d:href>")
        }
    }

    @Test("根元素不是 multistatus（如登录页 HTML）→ parse 错误")
    func nonMultistatusXMLRejected() {
        #expect(throws: WebDAVError.parse) {
            try parse("<html><body>Please sign in</body></html>")
        }
    }

    @Test("列表排序：目录优先，其次名称本地化排序")
    func displaySortPutsDirectoriesFirst() {
        let file = WebDAVEntry(
            href: "/dav/b.mp3", displayName: "b.mp3", isDirectory: false,
            contentLength: nil, lastModified: nil, contentType: nil
        )
        let otherFile = WebDAVEntry(
            href: "/dav/A.mp3", displayName: "A.mp3", isDirectory: false,
            contentLength: nil, lastModified: nil, contentType: nil
        )
        let directory = WebDAVEntry(
            href: "/dav/z/", displayName: "z", isDirectory: true,
            contentLength: nil, lastModified: nil, contentType: nil
        )
        let sorted = WebDAVEntry.displaySorted([file, otherFile, directory])
        #expect(sorted.map(\.displayName) == ["z", "A.mp3", "b.mp3"])
    }
}

// MARK: - ② 路径规则

struct WebDAVPathTests {
    @Test("base 规范化：补尾斜杠")
    func normalizeAddsTrailingSlash() throws {
        #expect(try WebDAVPath.normalizeBaseURL("https://example.com/dav").absoluteString == "https://example.com/dav/")
        #expect(try WebDAVPath.normalizeBaseURL("http://192.168.1.10:8080").absoluteString == "http://192.168.1.10:8080/")
    }

    @Test("base 规范化：去 query / fragment，保留用户名外的端口与路径")
    func normalizeStripsQueryAndFragment() throws {
        let url = try WebDAVPath.normalizeBaseURL("https://example.com:8443/my%20dav/?token=abc#frag")
        #expect(url.absoluteString == "https://example.com:8443/my%20dav/")
    }

    @Test("base 规范化：拒绝非 http(s) 与缺失主机")
    func normalizeRejectsNonHTTP() {
        #expect(throws: WebDAVError.invalidURL) {
            try WebDAVPath.normalizeBaseURL("ftp://example.com/dav")
        }
        #expect(throws: WebDAVError.invalidURL) {
            try WebDAVPath.normalizeBaseURL("example.com/dav")
        }
        #expect(throws: WebDAVError.invalidURL) {
            try WebDAVPath.normalizeBaseURL("")
        }
    }

    @Test("join：中文 / 空格 / # / % 只编码一次")
    func joinPercentEncodesOnce() throws {
        let base = try WebDAVPath.normalizeBaseURL("http://h/dav")
        let url = try WebDAVPath.url(base: base, path: "音乐/专辑 01/a#1%.mp3")
        #expect(
            url.absoluteString
                == "http://h/dav/%E9%9F%B3%E4%B9%90/%E4%B8%93%E8%BE%91%2001/a%231%25.mp3"
        )
    }

    @Test("join：base 已编码路径不二次编码")
    func joinDoesNotDoubleEncodeBase() throws {
        let base = try WebDAVPath.normalizeBaseURL("http://h/dav/%E9%9F%B3%E4%B9%90/")
        let url = try WebDAVPath.url(base: base, path: "a b.mp3")
        #expect(url.absoluteString == "http://h/dav/%E9%9F%B3%E4%B9%90/a%20b.mp3")
    }

    @Test("join：消解 ./ 与 ..，逃出 base 的 .. 视为非法")
    func joinResolvesDotSegments() throws {
        let base = try WebDAVPath.normalizeBaseURL("http://h/dav/")
        #expect(try WebDAVPath.url(base: base, path: "a/../b.mp3").absoluteString == "http://h/dav/b.mp3")
        #expect(throws: WebDAVError.invalidURL) {
            try WebDAVPath.url(base: base, path: "../etc/passwd")
        }
    }

    @Test("href → relative：绝对 URL / 绝对路径（带 base）/ 绝对路径（不带 base）/ 相对路径")
    func hrefToRelativePathVariants() {
        let basePath = "/dav/music/"
        #expect(
            WebDAVPath.relativePath(fromHref: "http://host:8080/dav/music/a.mp3", basePath: basePath)
                == "a.mp3"
        )
        #expect(WebDAVPath.relativePath(fromHref: "/dav/music/sub/a.mp3", basePath: basePath) == "sub/a.mp3")
        #expect(WebDAVPath.relativePath(fromHref: "/other/a.mp3", basePath: basePath) == "other/a.mp3")
        #expect(WebDAVPath.relativePath(fromHref: "sub/a.mp3", basePath: basePath) == "sub/a.mp3")
        #expect(WebDAVPath.relativePath(fromHref: "/dav/music/", basePath: basePath)?.isEmpty == true)
        #expect(WebDAVPath.relativePath(fromHref: String(), basePath: basePath) == nil)
    }

    @Test("href → relative：百分号解码 + 去 query")
    func hrefToRelativePathDecodes() {
        #expect(
            WebDAVPath.relativePath(
                fromHref: "/dav/%E9%9F%B3%E4%B9%90/%E6%AD%8C%E6%9B%B2.flac?x=1",
                basePath: "/dav/"
            )
                == "音乐/歌曲.flac"
        )
    }

    @Test("href → relative：前缀只按段边界剥离（/dav 不匹配 /davos）")
    func hrefPrefixMatchesOnSegmentBoundary() {
        #expect(WebDAVPath.relativePath(fromHref: "/davos/a.mp3", basePath: "/dav/") == "davos/a.mp3")
        #expect(WebDAVPath.relativePath(fromHref: "/dav/a.mp3", basePath: "/dav/") == "a.mp3")
    }
}

// MARK: - ③ 音频过滤

struct WebDAVAudioFilterTests {
    @Test("扩展名大小写不敏感；无扩展名 / 不支持扩展名不算")
    func extensionMatching() {
        #expect(WebDAVPath.isPlayableAudio(name: "song.MP3", isDirectory: false))
        #expect(WebDAVPath.isPlayableAudio(name: "song.Flac", isDirectory: false))
        #expect(WebDAVPath.isPlayableAudio(name: "song.ape", isDirectory: false))
        #expect(!WebDAVPath.isPlayableAudio(name: "song", isDirectory: false))
        #expect(!WebDAVPath.isPlayableAudio(name: "song.", isDirectory: false))
        #expect(!WebDAVPath.isPlayableAudio(name: "notes.txt", isDirectory: false))
        #expect(!WebDAVPath.isPlayableAudio(name: "cover.jpg", isDirectory: false))
    }

    @Test("目录不参与过滤（目录名叫 Live.mp3 也不算音频）")
    func directoryNeverCountsAsAudio() {
        #expect(!WebDAVPath.isPlayableAudio(name: "Live.mp3", isDirectory: true))
        let entries = [
            WebDAVEntry(href: "/d/", displayName: "Live.mp3", isDirectory: true, contentLength: nil, lastModified: nil, contentType: nil),
            WebDAVEntry(href: "/a.mp3", displayName: "a.mp3", isDirectory: false, contentLength: nil, lastModified: nil, contentType: nil),
            WebDAVEntry(href: "/b.txt", displayName: "b.txt", isDirectory: false, contentLength: nil, lastModified: nil, contentType: nil),
        ]
        #expect(WebDAVPath.audioFiles(in: entries).map(\.displayName) == ["a.mp3"])
    }

    @Test("白名单复用 LibraryAudioFormats.allSupported（不另写列表）")
    func whitelistIsSharedSourceOfTruth() {
        for ext in LibraryAudioFormats.allSupported {
            #expect(WebDAVPath.isPlayableAudio(name: "x.\(ext)", isDirectory: false))
        }
    }
}

/// WebDAV 专用 URLProtocol mock。
///
/// 为什么不复用 `MockURLProtocol`：它的 handler / 请求记录是进程级静态状态，
/// 与 MusicAPITests 并行执行时会互相覆盖（2026-12-11 CI 实测：Discogs 与 WebDAV 传输用例同时假红）。
/// 独立子类让两套 mock 状态彻底隔离；本套件自身仍 `.serialized`。
final class WebDAVMockURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    nonisolated(unsafe) static var handler: Handler?
    nonisolated(unsafe) static var receivedRequests: [URLRequest] = []

    static func reset() {
        handler = nil
        receivedRequests = []
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebDAVMockURLProtocol.self]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    static func jsonResponse(_ body: String, status: Int = 200, for request: URLRequest) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        WebDAVMockURLProtocol.receivedRequests.append(request)
        guard let handler = WebDAVMockURLProtocol.handler else {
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

// MARK: - ④ 传输错误映射（URLProtocol stub）

@Suite(.serialized)
struct WebDAVClientTransportTests {
    private func makeClient(session: URLSession? = nil) throws -> WebDAVClient {
        let config = try WebDAVConfig(rawBaseURL: "http://dav.example.com/dav", username: "alice")
        return try WebDAVClient(
            config: config,
            password: "secret",
            session: session ?? WebDAVMockURLProtocol.makeSession()
        )
    }

    private func listError() async throws -> any Error {
        let client = try makeClient()
        do {
            _ = try await client.list(path: "")
            Issue.record("list 应当失败")
            return WebDAVError.network
        } catch {
            return error
        }
    }

    @Test("401 → unauthorized；请求是 PROPFIND Depth:1 + Basic 头")
    func mapsUnauthorized() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { request in
            WebDAVMockURLProtocol.jsonResponse("denied", status: 401, for: request)
        }
        let error = try await listError()
        #expect(error as? WebDAVError == .unauthorized)

        let request = try #require(WebDAVMockURLProtocol.receivedRequests.first)
        #expect(request.httpMethod == "PROPFIND")
        #expect(request.value(forHTTPHeaderField: "Depth") == "1")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic YWxpY2U6c2VjcmV0")
        #expect(request.url?.absoluteString == "http://dav.example.com/dav/")
    }

    @Test("403 → forbidden")
    func mapsForbidden() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { request in
            WebDAVMockURLProtocol.jsonResponse("denied", status: 403, for: request)
        }
        #expect(try await listError() as? WebDAVError == .forbidden)
    }

    @Test("404 → notFound")
    func mapsNotFound() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { request in
            WebDAVMockURLProtocol.jsonResponse("missing", status: 404, for: request)
        }
        #expect(try await listError() as? WebDAVError == .notFound)
    }

    @Test("5xx → serverError(状态码)")
    func mapsServerError() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { request in
            WebDAVMockURLProtocol.jsonResponse("boom", status: 503, for: request)
        }
        #expect(try await listError() as? WebDAVError == .serverError(503))
    }

    @Test("超时 → network（URLError.timedOut）")
    func mapsTimeout() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { _ in throw URLError(.timedOut) }
        #expect(try await listError() as? WebDAVError == .network)
    }

    @Test("取消不得吞成 network：URLError.cancelled → CancellationError")
    func cancellationStaysCancellation() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { _ in throw URLError(.cancelled) }
        #expect(try await listError() is CancellationError)
    }

    @Test("207 正常响应：解析子项、剔除目录自身、目录优先")
    func listsDirectoryChildren() async throws {
        WebDAVMockURLProtocol.reset()
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response><d:href>/dav/music/</d:href><d:propstat><d:prop>
            <d:resourcetype><d:collection/></d:resourcetype></d:prop>
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/music/A%20Song.mp3</d:href><d:propstat><d:prop>
            <d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/music/sub/</d:href><d:propstat><d:prop>
            <d:displayname>sub</d:displayname>
            <d:resourcetype><d:collection/></d:resourcetype></d:prop>
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/music/b.flac</d:href><d:propstat><d:prop>
            <d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
        </d:multistatus>
        """
        WebDAVMockURLProtocol.handler = { request in
            WebDAVMockURLProtocol.jsonResponse(xml, status: 207, for: request)
        }
        let client = try makeClient()
        let entries = try await client.list(path: "music")

        #expect(entries.map(\.displayName) == ["sub", "A Song.mp3", "b.flac"])
        let request = try #require(WebDAVMockURLProtocol.receivedRequests.first)
        #expect(request.url?.absoluteString == "http://dav.example.com/dav/music/")

        // 播放层 URL：编码一次，可直接 GET
        let firstFile = try #require(entries.last)
        #expect(client.contentURL(for: firstFile).absoluteString == "http://dav.example.com/dav/music/b.flac")
    }

    @Test("probe 用 Depth:0 且失败上抛错误")
    func probeUsesDepthZero() async throws {
        WebDAVMockURLProtocol.reset()
        WebDAVMockURLProtocol.handler = { request in
            WebDAVMockURLProtocol.jsonResponse("<d:multistatus xmlns:d=\"DAV:\"/>", status: 207, for: request)
        }
        let client = try makeClient()
        try await client.probe()
        let request = try #require(WebDAVMockURLProtocol.receivedRequests.first)
        #expect(request.httpMethod == "PROPFIND")
        #expect(request.value(forHTTPHeaderField: "Depth") == "0")
    }
}

// MARK: - ⑤ 服务器设置 / 证书错误 / 本地化

@Suite("WebDAV 服务器设置与证书错误")
struct WebDAVServerSettingsAndCertificateTests {
    @Test("旧 JSON 无 trustSelfSignedCertificate → 默认 false")
    func legacyJSONDecodesTrustFalse() throws {
        let json = """
        {"servers":[{"id":"11111111-1111-1111-1111-111111111111","displayName":"NAS","serverURL":"https://nas.local/dav","username":"a","allowInsecureHTTP":true}],"cacheLimitBytes":1073741824,"offlineRetain":false}
        """
        let settings = try JSONDecoder().decode(WebDAVSettings.self, from: Data(json.utf8))
        let server = try #require(settings.servers.first)
        #expect(server.trustSelfSignedCertificate == false)
        #expect(server.allowInsecureHTTP == true)
        #expect(server.displayName == "NAS")
    }

    @Test("trustSelfSignedCertificate 新值 roundtrip")
    func trustRoundTrips() throws {
        let server = WebDAVServer(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            displayName: "NAS",
            serverURL: "https://nas.local:5006",
            username: "a",
            allowInsecureHTTP: false,
            trustSelfSignedCertificate: true
        )
        let data = try JSONEncoder().encode(WebDAVSettings(servers: [server]))
        let decoded = try JSONDecoder().decode(WebDAVSettings.self, from: data)
        #expect(decoded.servers.first?.trustSelfSignedCertificate == true)
        #expect(decoded == WebDAVSettings(servers: [server]))
    }

    @Test("makeConfig 传递 trustSelfSignedCertificate")
    func makeConfigPassesTrust() throws {
        let server = WebDAVServer(
            displayName: "NAS",
            serverURL: "https://nas.local:5006",
            username: "a",
            trustSelfSignedCertificate: true
        )
        let config = try WebDAVSettingsValidator.makeConfig(server)
        #expect(config.trustSelfSignedCertificate)
        #expect(config.baseURL.absoluteString == "https://nas.local:5006/")
        let plain = WebDAVServer(displayName: "NAS", serverURL: "https://nas.local:5006", username: "a")
        #expect(try WebDAVSettingsValidator.makeConfig(plain).trustSelfSignedCertificate == false)
    }

    @Test("证书类 URLError → certificateUntrusted；超时仍 network；取消仍 CancellationError")
    func transportErrorMapsCertificates() {
        let codes: [URLError.Code] = [
            .serverCertificateUntrusted,
            .serverCertificateHasBadDate,
            .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot,
            .clientCertificateRejected,
            .clientCertificateRequired,
        ]
        for code in codes {
            #expect(WebDAVClient.transportError(from: URLError(code)) as? WebDAVError == .certificateUntrusted)
        }
        #expect(WebDAVClient.transportError(from: URLError(.timedOut)) as? WebDAVError == .network)
        #expect(WebDAVClient.transportError(from: URLError(.cancelled)) is CancellationError)
    }

    @Test("WebDAVDownloader：证书错误 → .certificateUntrusted（不重试）")
    func downloaderMapsCertificates() {
        #expect(WebDAVDownloader.transportError(URLError(.serverCertificateUntrusted)) == .certificateUntrusted)
        #expect(WebDAVDownloadError.certificateUntrusted.isRetryable == false)
        #expect(WebDAVDownloader.transportError(URLError(.timedOut)) == .timeout)
    }

    @Test("WebDAVErrorPresentation：证书错误 → webdav_error_certificate_untrusted")
    func presentationMapsCertificateError() {
        #expect(
            WebDAVErrorPresentation.messageKey(for: WebDAVError.certificateUntrusted)
                == "webdav_error_certificate_untrusted"
        )
        #expect(
            WebDAVErrorPresentation.messageKey(for: WebDAVDownloadError.certificateUntrusted)
                == "webdav_error_certificate_untrusted"
        )
    }

    @Test("信任质询策略：仅显式开启 + serverTrust 才 useCredential")
    func trustPolicy() {
        #expect(WebDAVServerTrustPolicy.disposition(
            trustSelfSignedCertificate: true,
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            hasServerTrust: true
        ) == .useCredential)
        #expect(WebDAVServerTrustPolicy.disposition(
            trustSelfSignedCertificate: false,
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            hasServerTrust: true
        ) == .performDefaultHandling)
        #expect(WebDAVServerTrustPolicy.disposition(
            trustSelfSignedCertificate: true,
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic,
            hasServerTrust: true
        ) == .performDefaultHandling)
        #expect(WebDAVServerTrustPolicy.disposition(
            trustSelfSignedCertificate: true,
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            hasServerTrust: false
        ) == .performDefaultHandling)
    }
}

@Suite("WebDAV 新增文案 8 语言齐全")
struct WebDAVLocalizationCoverageTests {
    private static let keys = [
        "webdav_trust_self_signed",
        "webdav_trust_self_signed_footer",
        "webdav_address_help_title",
        "webdav_address_help_intro",
        "webdav_address_help_ports",
        "webdav_address_help_path",
        "webdav_address_help_transport",
        "webdav_address_help_nas",
        "webdav_address_help_selftest",
        "webdav_address_help_close",
        "webdav_error_certificate_untrusted",
        "webdav_server_missing",
        "mac_sidebar_webdav",
        "webdav_scrape_menu",
        "webdav_scrape_title",
        "webdav_scrape_pick_title",
        "webdav_scrape_writing",
        "webdav_scrape_done",
        "webdav_scrape_failed",
        "webdav_scrape_error_conflict",
        "webdav_scrape_error_rename_not_supported",
        "webdav_filter_name_title",
        "webdav_filter_name_placeholder",
        "webdav_filter_type_title",
        "webdav_filter_type_all",
        "webdav_filter_type_audio",
        "webdav_filter_type_directory",
        "webdav_filter_type_other",
        "webdav_filter_apply",
        "webdav_filter_result_count",
        "webdav_filter_empty_title",
        "webdav_sort_name",
        "webdav_sort_size",
        "webdav_sort_modified",
        "webdav_sort_type",
        "webdav_view_list",
        "webdav_view_grid",
        "webdav_library_menu_hint",
    ]
    private static let codes = ["en", "zh-Hans", "zh-Hant", "fr", "ru", "ja", "ko", "es"]

    @Test("8 个 lproj 都有新增 key")
    func allLocalesContainNewKeys() {
        var missing: [String] = []
        for code in Self.codes {
            for key in Self.keys where AppLanguageResources.localizedString(forKey: key, languageCode: code) == nil {
                missing.append("\(code):\(key)")
            }
        }
        #expect(missing.isEmpty, "缺文案：\(missing)")
    }
}
