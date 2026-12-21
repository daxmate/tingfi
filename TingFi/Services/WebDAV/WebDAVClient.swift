//
//  WebDAVClient.swift
//  TingFi
//
//  网络曲库一期 A 段 · WebDAV 只读客户端（2026-12-10）。
//
//  范围（用户已拍板）：只读浏览 + 探测 + 给播放层一个只读 URL；不做写操作（PUT/MKCOL/DELETE），
//  不做索引入库（二期）。认证为 Basic（密码由调用方传入，本批不入 Keychain）。
//
//  设计要点：
//  - `actor`：同一实例的 list 可并发（URLSession 本身并发），但不自建全局队列；
//    解析在 actor 内同步完成（响应体只有几 KB）。
//  - 超时：单请求 15s（`URLRequest.timeoutInterval`），不另设 session 级默认值。
//  - 取消：`CancellationError` 或 URLError.cancelled 一律透传为 `CancellationError`，
//    **绝不吞成 .network**（调用方需要区分「用户离开页面」与「网络坏了」）。
//  - 测试 seam：URLSession 注入（URLProtocol mock），没有第二套网络实现。
//

import Foundation

actor WebDAVClient {
    /// 单请求超时（秒）。任务包硬约束：≤ 15s。
    static let requestTimeout: TimeInterval = 15

    /// PROPFIND 请求体：只要列表 / 播放需要的 5 个属性（不请求配额等无关属性）。
    private static let propfindBody = Data(
        """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getcontenttype/></d:prop></d:propfind>
        """.utf8
    )

    /// 已规范化的根地址（尾斜杠、http(s)、无 query/fragment）。
    private nonisolated let baseURL: URL
    private nonisolated let authorizationHeader: String
    private nonisolated let session: URLSession

    /// - Parameters:
    ///   - config: 连接配置（baseURL 会再规范化一次，保证 actor 内部不变式）
    ///   - password: 明文密码（本批不落盘 / 不入 Keychain）
    ///   - session: 注入的会话（测试用 URLProtocol mock；nil = 由 WebDAVSessionFactory 按配置创建）
    init(config: WebDAVConfig, password: String, session: URLSession? = nil) throws {
        baseURL = try WebDAVPath.normalizeBaseURL(config.baseURL.absoluteString)
        authorizationHeader = Self.basicAuthorizationHeader(username: config.username, password: password)
        self.session = session ?? WebDAVSessionFactory.makeSession(
            trustSelfSignedCertificate: config.trustSelfSignedCertificate
        )
    }

    /// Basic 认证头的**唯一实现**（列表 / 下载共用；别处不得再拼一次）。
    nonisolated static func basicAuthorizationHeader(username: String, password: String) -> String {
        "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    // MARK: - 公开能力

    /// 连通 + 认证探测：对根目录发 PROPFIND Depth:0。
    /// 只关心 HTTP 结果（不解析 XML）：有的服务端对根目录返回的属性集不完整。
    func probe() async throws {
        _ = try await send(makeRequest(url: baseURL, depth: "0"))
    }

    /// 列出目录的直接子项（PROPFIND Depth:1），目录优先 + 本地化名称排序。
    ///
    /// - Parameter path: 相对 base 的**明文**路径（`""` 或 `"/"` = 根目录）。
    /// - Returns: 已剔除「目录自身」条目；服务端不返回子项时为空数组。
    func list(path: String) async throws -> [WebDAVEntry] {
        // list 的目标永远是集合：带尾斜杠，避免服务端 301（重定向会丢 Depth 语义的风险）。
        let url = try WebDAVPath.url(base: baseURL, path: path, isDirectory: true)
        let data = try await send(makeRequest(url: url, depth: "1"))
        let entries = try WebDAVMultistatusParser.parse(data)
        let requested = WebDAVPath.trimmedRelativePath(path)
        let children = Self.excludingDirectoryItself(entries, basePath: baseURL.path, requestedPath: requested)
        return WebDAVEntry.displaySorted(children)
    }

    /// 条目的只读播放 URL（GET 用）。
    ///
    /// 非隔离：播放层（主线程 / 音频线程）需要同步拿 URL，不为一次纯字符串拼装切 actor。
    /// baseURL 已在 init 校验，正常路径不会走到兜底分支。
    nonisolated func contentURL(for entry: WebDAVEntry) -> URL {
        let relative = WebDAVPath.relativePath(fromHref: entry.href, basePath: baseURL.path) ?? ""
        return (try? WebDAVPath.url(base: baseURL, path: relative)) ?? baseURL
    }

    // MARK: - 请求

    private func makeRequest(url: URL, depth: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.timeoutInterval = Self.requestTimeout
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue(depth, forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        if Task.isCancelled { throw CancellationError() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Self.transportError(from: error)
        }
        if Task.isCancelled { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw WebDAVError.network }
        let status = http.statusCode
        switch status {
        case 401:
            throw WebDAVError.unauthorized
        case 403:
            throw WebDAVError.forbidden
        case 404:
            throw WebDAVError.notFound
        default:
            break
        }
        if status >= 200, status < 300 { return data }
        if status >= 400, status < 600 { throw WebDAVError.serverError(status) }
        throw WebDAVError.network
    }

    /// 传输层错误映射。取消必须保持「取消」语义（见文件头）。
    nonisolated static func transportError(from error: any Error) -> any Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return CancellationError()
        }
        if WebDAVError.isCertificateFailure(error) {
            return WebDAVError.certificateUntrusted
        }
        return WebDAVError.network
    }

    // MARK: - 过滤

    /// 去掉 PROPFIND Depth:1 里必然包含的「目录自身」条目。
    private static func excludingDirectoryItself(
        _ entries: [WebDAVEntry],
        basePath: String,
        requestedPath: String
    ) -> [WebDAVEntry] {
        entries.filter { entry in
            guard let relative = WebDAVPath.relativePath(fromHref: entry.href, basePath: basePath) else {
                return false
            }
            return WebDAVPath.trimmedRelativePath(relative) != requestedPath
        }
    }
}
