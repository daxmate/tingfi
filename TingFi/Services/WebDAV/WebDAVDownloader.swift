//
//  WebDAVDownloader.swift
//  TingFi
//
//  网络曲库 T1 一期 · 带断点续传的下载器（2026-12-11）。
//
//  设计（spike §4.2）：
//  - GET + Basic 头（复用 WebDAVClient 的凭据注入口径：username:password base64）。
//  - 断点续传：`Range: bytes=<已有>-` + `If-Range`（优先 Last-Modified）。
//    服务端 206 → 追加；返回 200 → 从 0 重下（截断 .part）。
//  - 下载写 `.part`；**完成后校验 Content-Length == 文件大小**，再原子改名。
//  - 失败重试最多 2 次（共 3 次尝试），指数退避 0.5s / 1s（可注入，单测无需真等）。
//  - 起播门槛：一期一律等「整段下载完成」再交给播放层（宁慢不错；spike §7.7 的
//    1MB 提前出声属于二期，本批不做）。
//
//  纯逻辑（请求头 / 期望长度 / 重试延迟）单独成 `WebDAVDownloadPlan`，测试不碰网络。
//

import Foundation

// MARK: - 错误

enum WebDAVDownloadError: Error, Equatable, Sendable {
    /// 401：用户名 / 密码错误
    case unauthorized
    /// 403：无权读取
    case forbidden
    /// 404：远程文件被删 / 改名
    case notFound
    /// 超时（含请求超时 / 网络超时）
    case timeout
    /// 其它传输层失败（断网 / DNS 等）
    case network
    /// 服务器证书不受信任（自签名 / 过期 / 根证书未知等）
    case certificateUntrusted
    /// 服务端 5xx / 其它 4xx
    case serverError(Int)
    /// 磁盘剩余空间不足
    case insufficientSpace
    /// Content-Length 与实际落盘字节不符（半截文件绝不改名）
    case incomplete(expected: Int64, actual: Int64)
    /// 本地写盘失败
    case writeFailed

    /// 是否值得重试（认证 / 不存在 / 空间不足不重试）。
    var isRetryable: Bool {
        switch self {
        case .timeout, .network, .incomplete:
            return true
        case .serverError(let status):
            return status >= 500 || status == 408 || status == 429
        case .unauthorized, .forbidden, .notFound, .insufficientSpace, .writeFailed, .certificateUntrusted:
            return false
        }
    }
}

// MARK: - 纯逻辑

enum WebDAVDownloadPlan {
    /// 已有字节 → Range 头；0 字节不发 Range。
    static func rangeHeader(existingBytes: Int64) -> String? {
        existingBytes > 0 ? "bytes=\(existingBytes)-" : nil
    }

    /// If-Range 值：HTTP-date（GMT）。服务端可用来判断续传是否仍然有效。
    static func ifRangeHeader(lastModified: Date?) -> String? {
        guard let lastModified else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: lastModified)
    }

    /// 本次响应完成后的期望总字节数（nil = 服务端未给长度，无法校验）。
    static func expectedTotalBytes(
        status: Int,
        contentLength: Int64?,
        existingBytes: Int64
    ) -> Int64? {
        guard let contentLength else { return nil }
        if status == 206 { return existingBytes + contentLength }
        return contentLength
    }

    /// 带 Range 请求却拿到 200 = 服务端忽略了续传 → 必须从 0 重写。
    static func shouldRestart(status: Int, existingBytes: Int64) -> Bool {
        status == 200 && existingBytes > 0
    }

    /// Content-Range: `bytes 100-199/200` 的起点（用于校验续传位置）。
    static func contentRangeStart(_ raw: String?) -> Int64? {
        guard let raw,
              let rangePart = raw.split(separator: " ").dropFirst().first,
              let start = rangePart.split(separator: "-").first
        else { return nil }
        return Int64(start)
    }

    /// 重试退避：第 1 次失败 0.5s，第 2 次 1.0s（指数）。
    static func retryDelay(afterAttempt attempt: Int) -> TimeInterval {
        0.5 * pow(2, Double(max(0, attempt)))
    }

    static let maxRetries = 2
}

// MARK: - 错误展示

/// 错误 → 本地化 key（UI 只查表，不拼文案；8 语言同步）。
enum WebDAVErrorPresentation {
    static func messageKey(for error: any Error) -> String {
        if let download = error as? WebDAVDownloadError {
            switch download {
            case .unauthorized: return "webdav_error_unauthorized"
            case .forbidden: return "webdav_error_forbidden"
            case .notFound: return "webdav_error_not_found"
            case .timeout: return "webdav_error_timeout"
            case .network: return "webdav_error_network"
            case .certificateUntrusted: return "webdav_error_certificate_untrusted"
            case .serverError: return "webdav_error_server"
            case .insufficientSpace: return "webdav_error_space"
            case .incomplete: return "webdav_error_incomplete"
            case .writeFailed: return "webdav_error_write"
            }
        }
        if let write = error as? WebDAVWriteError {
            switch write {
            case .unauthorized: return "webdav_error_unauthorized"
            case .forbidden: return "webdav_error_forbidden"
            case .notFound: return "webdav_error_not_found"
            case .network: return "webdav_error_network"
            case .timeout: return "webdav_error_timeout"
            case .insufficientStorage: return "webdav_error_space"
            case .conflict: return "webdav_scrape_error_conflict"
            case .notSupported: return "webdav_error_server"
            case .renameNotSupported: return "webdav_scrape_error_rename_not_supported"
            case .serverError: return "webdav_error_server"
            case .cancelled: return "webdav_cancelled"
            }
        }
        if let webdav = error as? WebDAVError {
            switch webdav {
            case .unauthorized: return "webdav_error_unauthorized"
            case .forbidden: return "webdav_error_forbidden"
            case .notFound: return "webdav_error_not_found"
            case .network: return "webdav_error_network"
            case .certificateUntrusted: return "webdav_error_certificate_untrusted"
            case .serverError: return "webdav_error_server"
            case .parse, .invalidURL: return "webdav_error_invalid"
            }
        }
        if error is WebDAVTrackLocatorError { return "webdav_error_invalid" }
        if error is CancellationError { return "webdav_cancelled" }
        return "webdav_error_network"
    }
}

// MARK: - 下载器

actor WebDAVDownloader {
    /// 单请求超时（与 WebDAVClient 一致，≤15s）。
    static let requestTimeout: TimeInterval = 15
    /// 流式写入块（256KB）：进度更新粒度 + 内存上界。
    private static let writeChunkBytes = 262_144

    private let baseURL: URL
    private let authorizationHeader: String
    private let session: URLSession
    private let cache: WebDAVCacheStore
    private let gate: WebDAVDownloadGate
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    init(
        config: WebDAVConfig,
        password: String,
        session: URLSession? = nil,
        cache: WebDAVCacheStore,
        gate: WebDAVDownloadGate,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) throws {
        baseURL = try WebDAVPath.normalizeBaseURL(config.baseURL.absoluteString)
        authorizationHeader = WebDAVClient.basicAuthorizationHeader(
            username: config.username,
            password: password
        )
        self.session = session ?? WebDAVSessionFactory.makeSession(
            trustSelfSignedCertificate: config.trustSelfSignedCertificate
        )
        self.cache = cache
        self.gate = gate
        self.sleep = sleep
    }

    /// 下载远程文件到本地缓存；完成返回 final URL（命中缓存时直接返回）。
    ///
    /// - Parameters:
    ///   - entry: 列表条目（提供 Content-Length / Last-Modified）
    ///   - remotePath: 相对 base 的明文路径
    ///   - offlineRetained: 完成后是否标记「离线保留」（永不淘汰）
    ///   - progress: (已写字节, 期望总字节?)；在 actor 外回调，UI 自行切主线程
    func download(
        entry: WebDAVEntry,
        remotePath: String,
        offlineRetained: Bool,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> URL {
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: remotePath)

        if let cached = await cache.cachedURL(baseURL: baseURL, remotePath: remotePath) {
            try? await cache.touch(relativePath: relativePath)
            return cached
        }

        await gate.acquire(relativePath)
        // 排队期间别的调用可能已完成：拿到闸门后再查一次命中，避免同一文件重复下载。
        if let cached = await cache.cachedURL(baseURL: baseURL, remotePath: remotePath) {
            await gate.release(relativePath)
            try? await cache.touch(relativePath: relativePath)
            return cached
        }
        do {
            let url = try await downloadLocked(
                entry: entry,
                remotePath: remotePath,
                relativePath: relativePath,
                offlineRetained: offlineRetained,
                progress: progress
            )
            await gate.release(relativePath)
            return url
        } catch {
            await gate.release(relativePath)
            throw error
        }
    }

    // MARK: 内部

    private func downloadLocked(
        entry: WebDAVEntry,
        remotePath: String,
        relativePath: String,
        offlineRetained: Bool,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> URL {
        let (partURL, finalURL) = try await cache.prepare(baseURL: baseURL, remotePath: remotePath)
        let targetURL = try WebDAVPath.url(base: baseURL, path: remotePath)

        var lastError: WebDAVDownloadError?
        for attempt in 0 ... WebDAVDownloadPlan.maxRetries {
            if attempt > 0, let lastError {
                guard lastError.isRetryable else { throw lastError }
                try await sleep(WebDAVDownloadPlan.retryDelay(afterAttempt: attempt - 1))
            }
            try Task.checkCancellation()
            do {
                let size = try await attemptDownload(
                    entry: entry,
                    targetURL: targetURL,
                    partURL: partURL,
                    progress: progress
                )
                try Task.checkCancellation()
                try await cache.commit(
                    part: partURL,
                    final: finalURL,
                    relativePath: relativePath,
                    size: size,
                    offlineRetained: offlineRetained
                )
                return finalURL
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as WebDAVDownloadError {
                lastError = error
                if !error.isRetryable { throw error }
            } catch {
                lastError = WebDAVDownloadError.network
            }
        }
        throw lastError ?? WebDAVDownloadError.network
    }

    /// 单次尝试（可续传）。返回落盘总字节数（已校验）。
    private func attemptDownload(
        entry: WebDAVEntry,
        targetURL: URL,
        partURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> Int64 {
        var existing = existingBytes(at: partURL)

        var request = URLRequest(url: targetURL)
        request.httpMethod = "GET"
        request.timeoutInterval = Self.requestTimeout
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        if let range = WebDAVDownloadPlan.rangeHeader(existingBytes: existing) {
            request.setValue(range, forHTTPHeaderField: "Range")
            if let ifRange = WebDAVDownloadPlan.ifRangeHeader(lastModified: entry.lastModified) {
                request.setValue(ifRange, forHTTPHeaderField: "If-Range")
            }
        }

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Self.transportError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw WebDAVDownloadError.network }

        // 状态 → 语义
        switch http.statusCode {
        case 200, 206:
            break
        case 401:
            throw WebDAVDownloadError.unauthorized
        case 403:
            throw WebDAVDownloadError.forbidden
        case 404:
            throw WebDAVDownloadError.notFound
        case 416:
            // 续传越界：丢弃片段重来一次（下一次 attempt 从 0 开始）。
            try? FileManager.default.removeItem(at: partURL)
            throw WebDAVDownloadError.serverError(416)
        default:
            if http.statusCode >= 400 {
                throw WebDAVDownloadError.serverError(http.statusCode)
            }
            throw WebDAVDownloadError.network
        }

        if WebDAVDownloadPlan.shouldRestart(status: http.statusCode, existingBytes: existing) {
            existing = 0
        }
        if http.statusCode == 206,
           let start = WebDAVDownloadPlan.contentRangeStart(
               http.value(forHTTPHeaderField: "Content-Range")
           ),
           start != existing {
            // 服务端给的区间不是我们要的起点：丢弃片段，按可重试传输错误重来（下一轮从 0 开始）。
            try? FileManager.default.removeItem(at: partURL)
            throw WebDAVDownloadError.network
        }
        if existing == 0 {
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
        } else if !FileManager.default.fileExists(atPath: partURL.path) {
            existing = 0
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }

        let contentLength = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
        let expected = WebDAVDownloadPlan.expectedTotalBytes(
            status: http.statusCode,
            contentLength: contentLength,
            existingBytes: existing
        )
        if let expected, expected > existing {
            try ensureFreeSpace(atLeast: expected - existing)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: partURL)
        } catch {
            throw WebDAVDownloadError.writeFailed
        }
        defer { try? handle.close() }
        if existing > 0 {
            do { try handle.seekToEnd() } catch { throw WebDAVDownloadError.writeFailed }
        } else {
            do { try handle.truncate(atOffset: 0) } catch { throw WebDAVDownloadError.writeFailed }
        }

        var written = existing
        var buffer = Data()
        buffer.reserveCapacity(Self.writeChunkBytes)
        progress(written, expected)

        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)
                if buffer.count >= Self.writeChunkBytes {
                    try write(buffer, to: handle)
                    written += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    progress(written, expected)
                }
            }
            if !buffer.isEmpty {
                try write(buffer, to: handle)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                progress(written, expected)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Self.transportError(error)
        }

        if let expected, written != expected {
            // 半截文件：保留 .part 供下次续传（超长则截断，防 Range 越界）。
            if written > expected {
                if let truncating = try? FileHandle(forWritingTo: partURL) {
                    try? truncating.truncate(atOffset: UInt64(expected))
                    try? truncating.close()
                }
                written = expected
            }
            throw WebDAVDownloadError.incomplete(expected: expected, actual: written)
        }
        return written
    }

    private func write(_ data: Data, to handle: FileHandle) throws {
        do { try handle.write(contentsOf: data) } catch { throw WebDAVDownloadError.writeFailed }
    }

    private func existingBytes(at url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return 0 }
        return max(0, size)
    }

    /// 磁盘空间预检（拿不到容量时跳过，不阻断下载）。
    private func ensureFreeSpace(atLeast bytes: Int64) throws {
        guard let root = try? FileManager.default.attributesOfFileSystem(forPath: cache.rootURL.path),
              let free = (root[.systemFreeSize] as? NSNumber)?.int64Value
        else { return }
        if free < bytes { throw WebDAVDownloadError.insufficientSpace }
    }

    nonisolated static func transportError(_ error: any Error) -> WebDAVDownloadError {
        if WebDAVError.isCertificateFailure(error) { return .certificateUntrusted }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return .timeout
            case .cancelled: return .network
            default: return .network
            }
        }
        return .network
    }
}
