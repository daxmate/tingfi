//
//  WebDAVModels.swift
//  TingFi
//
//  网络曲库一期 A 段 · WebDAV 底座模型 + multistatus 纯解析（2026-12-10）。
//
//  口径（用户已拍板）：
//  - 一期只读浏览远程目录 + 播放 + 可选离线缓存；**不把远程内容索引进本地 DB**（二期）。
//  - 本文件只放数据形状与「线上格式 → 模型」的纯解析，不做网络（网络在 WebDAVClient）。
//  - 错误文案统一英文：二期统一 i18n，本批不加本地化 key。
//

import Foundation

// MARK: - 错误

/// WebDAV 曲目本地解析错误（放共享模型文件：WebDAVDownloader 的错误映射与
/// TingFiMacTests 源表都会编译到它，避免把整份 WebDAVTrackLocator 拖进测试 target）。
enum WebDAVTrackLocatorError: Error, Equatable, Sendable {
    /// 行缺少 server id / remote path。
    case invalidTrack
    /// 本机已无这台服务器的配置（设置被删）。
    case serverMissing
}

// MARK: - 模型

/// 远程目录条目（列表 / 播放 / 缓存共用同一形状）。
struct WebDAVEntry: Sendable, Equatable, Identifiable {
    /// 服务端原始 href（可能未解码、可能是绝对 URL / 绝对路径 / 相对路径）
    let href: String
    /// 展示名（优先服务端 displayname；缺失时取 href 末段解码值）
    let displayName: String
    /// 是否目录（resourcetype 含 collection）
    let isDirectory: Bool
    /// 字节数（服务端未给 = nil；目录通常为 nil）
    let contentLength: Int64?
    /// 最后修改时间（缺失 / 格式不认识 = nil）
    let lastModified: Date?
    /// MIME（audio/mpeg 等；服务端未给 = nil）
    let contentType: String?

    var id: String { href }
}

extension WebDAVEntry {
    /// 列表展示顺序：目录优先，其次按展示名做本地化排序（大小写 / 数字感知）。
    /// 名称完全相同时按 href 兜底，保证排序稳定（同一份响应多次排序结果一致）。
    static func displaySorted(_ entries: [WebDAVEntry]) -> [WebDAVEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if order == .orderedSame { return lhs.href < rhs.href }
            return order == .orderedAscending
        }
    }
}

/// 连接配置。**密码不落这里**（本批由调用方传入，Keychain 二期）。
struct WebDAVConfig: Sendable, Equatable {
    /// 已规范化的根地址（保证 http(s)、以 `/` 结尾、无 query/fragment）
    let baseURL: URL
    let username: String
    /// 是否信任自签名证书（仅对这台服务器生效；默认 false）
    let trustSelfSignedCertificate: Bool

    /// 直接给已规范化的 URL（调用方自负规范化责任）。
    init(baseURL: URL, username: String, trustSelfSignedCertificate: Bool = false) {
        self.baseURL = baseURL
        self.username = username
        self.trustSelfSignedCertificate = trustSelfSignedCertificate
    }

    /// 从用户输入的原始地址构造：补尾斜杠、拒绝非 http(s)。
    init(rawBaseURL: String, username: String, trustSelfSignedCertificate: Bool = false) throws {
        self.baseURL = try WebDAVPath.normalizeBaseURL(rawBaseURL)
        self.username = username
        self.trustSelfSignedCertificate = trustSelfSignedCertificate
    }
}

// MARK: - 错误

/// WebDAV 失败原因。文案为英文（二期统一 i18n，本批刻意不走 `.localized`）。
enum WebDAVError: Error, Equatable, Sendable {
    /// 401：用户名 / 密码错误或服务端要求别的认证方式
    case unauthorized
    /// 403：认证通过但无权访问该路径
    case forbidden
    /// 404：路径不存在（目录被删 / 改名）
    case notFound
    /// 其它 4xx/5xx（携带 HTTP 状态码）
    case serverError(Int)
    /// 传输层失败（断网 / DNS / 超时等）
    case network
    /// 服务器证书不受信任（自签名 / 过期 / 根证书未知等）
    case certificateUntrusted
    /// 响应不是合法的 WebDAV multistatus（非 XML / 结构不符）
    case parse
    /// 地址本身不合法（非 http(s)、缺主机等）
    case invalidURL
}

extension WebDAVError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "The server rejected the username or password."
        case .forbidden:
            return "You do not have permission to open this folder."
        case .notFound:
            return "This folder or file no longer exists on the server."
        case .serverError(let status):
            return "The server returned an error (HTTP \(status))."
        case .network:
            return "Could not reach the server. Check the address and your network."
        case .certificateUntrusted:
            return "The server certificate is not trusted. If the NAS uses a self-signed certificate, enable Trust Self-Signed Certificate."
        case .parse:
            return "The server response was not understood. Check that the address points to a WebDAV folder."
        case .invalidURL:
            return "The server address is not a valid http or https URL."
        }
    }
}

extension WebDAVError {
    /// 传输层错误是否是证书类失败（客户端与下载器共用的唯一判据）。
    static func isCertificateFailure(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return true
        default:
            return false
        }
    }
}

/// 写通道（刮削写回：PUT / MOVE / DELETE）错误分类。
/// 取消不走本枚举，统一透传 `CancellationError`（与读通道口径一致）。
enum WebDAVWriteError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden
    case notFound
    case conflict
    case insufficientStorage
    case notSupported
    /// MOVE 不被支持且本次请求需要改名：不能降级直接 PUT（会在服务器留下新旧两份）
    case renameNotSupported
    case serverError(Int)
    case timeout
    case network
    case cancelled
}

// MARK: - multistatus 解析（纯逻辑，无网络）

/// PROPFIND 响应（RFC 4918 multistatus）→ `WebDAVEntry`。
///
/// 兼容：命名空间前缀（`D:response` / 默认命名空间）、绝对 URL / 绝对路径 / 相对路径 href、
/// 缺 content-length、displayname 为空、多 propstat（首个非空值生效）。
enum WebDAVMultistatusParser {
    /// 解析一份 multistatus 响应体。空 multistatus（无 response）= 空数组。
    static func parse(_ data: Data) throws -> [WebDAVEntry] {
        guard !data.isEmpty else { throw WebDAVError.parse }
        let delegate = MultistatusDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false

        let ok = parser.parse()
        if !ok || delegate.sawParseProblem || !delegate.sawMultistatusRoot {
            throw WebDAVError.parse
        }
        return delegate.entries
    }
}

/// XMLParser 回调的实现细节（仅本文件可见）。
private final class MultistatusDelegate: NSObject, XMLParserDelegate {
    private struct Builder {
        var href: String?
        var displayName: String?
        var contentLength: Int64?
        var lastModified: Date?
        var contentType: String?
        var isCollection = false
    }

    private enum Field {
        case href, displayName, contentLength, lastModified, contentType
    }

    private(set) var entries: [WebDAVEntry] = []
    private(set) var sawMultistatusRoot = false
    private(set) var sawParseProblem = false

    private var current: Builder?
    private var field: Field?
    private var buffer = ""

    private let rfc1123: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    private let iso8601 = ISO8601DateFormatter()

    // MARK: XMLParserDelegate

    func parser(
        _: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes _: [String: String] = [:]
    ) {
        let name = Self.localName(elementName)
        if name == "multistatus" { sawMultistatusRoot = true }
        if name == "response" {
            current = Builder()
            field = nil
            buffer = ""
            return
        }
        guard current != nil else { return }
        switch name {
        case "href": field = .href; buffer = ""
        case "displayname": field = .displayName; buffer = ""
        case "getcontentlength": field = .contentLength; buffer = ""
        case "getlastmodified": field = .lastModified; buffer = ""
        case "getcontenttype": field = .contentType; buffer = ""
        case "collection": current?.isCollection = true
        default: break
        }
    }

    func parser(_: XMLParser, foundCharacters string: String) {
        guard field != nil else { return }
        buffer += string
    }

    func parser(
        _: XMLParser,
        didEndElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?
    ) {
        let name = Self.localName(elementName)
        if name == "response" {
            if let builder = current { appendEntry(from: builder) }
            current = nil
            field = nil
            buffer = ""
            return
        }
        guard var builder = current else { return }
        defer {
            field = nil
            buffer = ""
        }
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href":
            if builder.href == nil, !value.isEmpty { builder.href = value }
        case "displayname":
            if builder.displayName == nil, !value.isEmpty { builder.displayName = value }
        case "getcontentlength":
            if builder.contentLength == nil, !value.isEmpty { builder.contentLength = Int64(value) }
        case "getlastmodified":
            if builder.lastModified == nil, !value.isEmpty { builder.lastModified = parseDate(value) }
        case "getcontenttype":
            if builder.contentType == nil, !value.isEmpty { builder.contentType = value }
        default:
            break
        }
        current = builder
    }

    func parser(_: XMLParser, parseErrorOccurred parseError: any Error) {
        sawParseProblem = true
        _ = parseError
    }

    // MARK: 组装

    private func appendEntry(from builder: Builder) {
        guard let href = builder.href, !href.isEmpty else { return }
        let fallbackName = Self.lastPathComponent(of: href)
        let name = builder.displayName ?? fallbackName
        guard !name.isEmpty else { return }
        entries.append(
            WebDAVEntry(
                href: href,
                displayName: name,
                isDirectory: builder.isCollection,
                contentLength: builder.contentLength,
                lastModified: builder.lastModified,
                contentType: builder.contentType
            )
        )
    }

    private func parseDate(_ raw: String) -> Date? {
        if let date = rfc1123.date(from: raw) { return date }
        return iso8601.date(from: raw)
    }

    /// 去掉命名空间前缀并小写（`D:response` → `response`）。
    private static func localName(_ elementName: String) -> String {
        let raw = elementName.split(separator: ":").last.map(String.init) ?? elementName
        return raw.lowercased()
    }

    /// href 的末段显示名（百分号解码后）；忽略结尾斜杠。
    private static func lastPathComponent(of href: String) -> String {
        var path = href
        if let index = path.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            path = String(path[..<index])
        }
        if let decoded = path.removingPercentEncoding { path = decoded }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.last.map(String.init) ?? ""
    }
}
