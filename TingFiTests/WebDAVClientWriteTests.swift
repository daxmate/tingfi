//
//  WebDAVClientWriteTests.swift
//  TingFiTests
//
//  网络曲库 · WebDAV 写通道防回归（2026-12-22）：PUT / MOVE / DELETE 请求形状与状态码映射。
//

import Foundation
import Testing

@testable import TingFi

/// 写通道专用 URLProtocol mock（独立于 WebDAVClientTests 的 mock，防并行套件互相覆盖）。
final class WebDAVWriteMockURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    nonisolated(unsafe) static var handler: Handler?
    nonisolated(unsafe) static var receivedRequests: [URLRequest] = []

    static func reset() {
        handler = nil
        receivedRequests = []
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebDAVWriteMockURLProtocol.self]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    static func response(_ request: URLRequest, status: Int) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/plain"]
        )!
        return (response, Data())
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        WebDAVWriteMockURLProtocol.receivedRequests.append(request)
        guard let handler = WebDAVWriteMockURLProtocol.handler else {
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

@Suite(.serialized)
struct WebDAVClientWriteTests {
    private func makeClient() throws -> WebDAVClient {
        let config = try WebDAVConfig(rawBaseURL: "http://dav.example.com/dav", username: "alice")
        return try WebDAVClient(
            config: config,
            password: "secret",
            session: WebDAVWriteMockURLProtocol.makeSession()
        )
    }

    private func makeTempFile(_ contents: String = "audio-bytes") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("webdav-write-\(UUID().uuidString).mp3")
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: PUT

    @Test("PUT：方法 / 编码 URL / Basic 头 / Content-Type / 2xx 成功")
    func putSendsExpectedRequest() async throws {
        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { request in
            WebDAVWriteMockURLProtocol.response(request, status: 201)
        }
        let file = try makeTempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try makeClient()
        try await client.put(remotePath: "music/中文 歌.mp3", fileURL: file, contentType: "audio/mpeg")

        let request = try #require(WebDAVWriteMockURLProtocol.receivedRequests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "http://dav.example.com/dav/music/%E4%B8%AD%E6%96%87%20%E6%AD%8C.mp3")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic YWxpY2U6c2VjcmV0")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "audio/mpeg")
        #expect(WebDAVClient.writeTimeout == 300)
    }

    @Test("PUT 状态码映射：401/403/404/507/412/500")
    func putMapsStatusCodes() async throws {
        let file = try makeTempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let expectations: [(Int, WebDAVWriteError)] = [
            (401, .unauthorized),
            (403, .forbidden),
            (404, .notFound),
            (507, .insufficientStorage),
            (412, .conflict),
            (500, .serverError(500)),
        ]
        for (status, expected) in expectations {
            WebDAVWriteMockURLProtocol.reset()
            WebDAVWriteMockURLProtocol.handler = { request in
                WebDAVWriteMockURLProtocol.response(request, status: status)
            }
            let client = try makeClient()
            await #expect(throws: expected) {
                try await client.put(remotePath: "a.mp3", fileURL: file, contentType: nil)
            }
        }
    }

    // MARK: MOVE

    @Test("MOVE：方法 / Destination 绝对 URL / Overwrite F / 201 成功")
    func moveSendsExpectedRequest() async throws {
        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { request in
            WebDAVWriteMockURLProtocol.response(request, status: 201)
        }
        let client = try makeClient()
        try await client.move(from: "music/a.mp3", to: "music/b b.mp3", overwrite: false)

        let request = try #require(WebDAVWriteMockURLProtocol.receivedRequests.first)
        #expect(request.httpMethod == "MOVE")
        #expect(request.url?.absoluteString == "http://dav.example.com/dav/music/a.mp3")
        #expect(request.value(forHTTPHeaderField: "Destination") == "http://dav.example.com/dav/music/b%20b.mp3")
        #expect(request.value(forHTTPHeaderField: "Overwrite") == "F")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic YWxpY2U6c2VjcmV0")
    }

    @Test("MOVE overwrite=true → Overwrite T；405/501 → notSupported；412 → conflict；204 成功")
    func moveMapsStatusCodesAndOverwriteFlag() async throws {
        let client = try makeClient()

        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { request in
            WebDAVWriteMockURLProtocol.response(request, status: 204)
        }
        try await client.move(from: "a.mp3", to: "b.mp3", overwrite: true)
        let overwriteRequest = try #require(WebDAVWriteMockURLProtocol.receivedRequests.first)
        #expect(overwriteRequest.value(forHTTPHeaderField: "Overwrite") == "T")

        let failures: [(Int, WebDAVWriteError)] = [
            (405, .notSupported),
            (501, .notSupported),
            (412, .conflict),
            (409, .conflict),
        ]
        for (status, expected) in failures {
            WebDAVWriteMockURLProtocol.reset()
            WebDAVWriteMockURLProtocol.handler = { request in
                WebDAVWriteMockURLProtocol.response(request, status: status)
            }
            await #expect(throws: expected) {
                try await client.move(from: "a.mp3", to: "b.mp3", overwrite: false)
            }
        }
    }

    // MARK: DELETE

    @Test("DELETE：方法正确；204 成功；404 视同成功")
    func deleteTreats404AsSuccess() async throws {
        let client = try makeClient()
        for status in [204, 404] {
            WebDAVWriteMockURLProtocol.reset()
            WebDAVWriteMockURLProtocol.handler = { request in
                WebDAVWriteMockURLProtocol.response(request, status: status)
            }
            try await client.delete(remotePath: "music/.a.tingfi-tmp-x.mp3")
            let request = try #require(WebDAVWriteMockURLProtocol.receivedRequests.first)
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.absoluteString == "http://dav.example.com/dav/music/.a.tingfi-tmp-x.mp3")
        }
    }

    @Test("DELETE 非 404 错误 → 分类错误")
    func deleteMapsErrors() async throws {
        let client = try makeClient()
        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { request in
            WebDAVWriteMockURLProtocol.response(request, status: 403)
        }
        await #expect(throws: WebDAVWriteError.forbidden) {
            try await client.delete(remotePath: "a.mp3")
        }
    }

    // MARK: 传输层

    @Test("传输层：超时 → timeout；取消 → CancellationError；其他 → network")
    func transportErrorMapping() async throws {
        let client = try makeClient()

        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { _ in throw URLError(.timedOut) }
        await #expect(throws: WebDAVWriteError.timeout) {
            try await client.delete(remotePath: "a.mp3")
        }

        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { _ in throw URLError(.cancelled) }
        do {
            try await client.delete(remotePath: "a.mp3")
            Issue.record("应当抛出 CancellationError")
        } catch {
            #expect(error is CancellationError)
        }

        WebDAVWriteMockURLProtocol.reset()
        WebDAVWriteMockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: WebDAVWriteError.network) {
            let file = try makeTempFile()
            defer { try? FileManager.default.removeItem(at: file) }
            try await client.put(remotePath: "a.mp3", fileURL: file, contentType: nil)
        }
    }
}
