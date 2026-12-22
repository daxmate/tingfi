//
//  WebDAVPath.swift
//  TingFi
//
//  网络曲库一期 A 段 · WebDAV 地址与路径规则（2026-12-10）。
//
//  为什么单独成文件：URL 规范化 / 百分号编码 / href→相对路径 是**同一语义**，
//  列表、播放、缓存三处都要用；散落实现必然漂移（本仓库多次踩过）。
//  这里只做纯函数，不碰网络。
//
//  编码口径：路径参数一律按「明文」传入（用户输入 / displayName / 已解码的相对路径），
//  由本文件逐段百分号编码；href 一律按「服务端原样」传入，由本文件解码。
//  因此 join / href 往返是幂等的（中文、空格、#、% 都只编码一次）。
//

import Foundation

enum WebDAVPath {
    /// 根地址规范化：校验 http(s) + 主机，去 query/fragment/账号，补尾斜杠。
    ///
    /// 尾斜杠是**必需**的：所有相对路径都按「base 是目录」拼接，
    /// 少了斜杠 `http://h/dav` + `a.mp3` 会被解析成 `http://h/a.mp3`。
    static func normalizeBaseURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed, encodingInvalidCharacters: true),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { throw WebDAVError.invalidURL }

        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil

        var path = components.percentEncodedPath
        if path.isEmpty { path = "/" }
        if !path.hasSuffix("/") { path += "/" }
        components.percentEncodedPath = path

        guard let normalized = components.url else { throw WebDAVError.invalidURL }
        return normalized
    }

    /// 目录 / 文件名（可含多级、中文、空格、#、%）→ 完整 URL。
    ///
    /// - `path` 按明文处理（`"` 与 `..` 会被消解；逃出 base 的 `..` 视为非法）。
    /// - 编码只做一次：`%` 会被编码成 `%25`，不会把服务端已编码的串二次编码。
    /// - Parameter isDirectory: 目标是集合时补尾斜杠（WebDAV 惯例：集合 URL 以 `/` 结尾，
    ///   多数服务器对缺斜杠的 PROPFIND 会 301，客户端不跟方法重写，直接带斜杠更稳）。
    static func url(base: URL, path: String, isDirectory: Bool = false) throws -> URL {
        let segments = try normalizedSegments(of: path)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw WebDAVError.invalidURL
        }
        var encoded = components.percentEncodedPath
        if !encoded.hasSuffix("/") { encoded += "/" }
        encoded += segments.map(encodeSegment).joined(separator: "/")
        if isDirectory, !encoded.hasSuffix("/") { encoded += "/" }
        components.percentEncodedPath = encoded
        guard let url = components.url else { throw WebDAVError.invalidURL }
        return url
    }

    /// PROPFIND 的 href → 相对 base 的**已解码**路径（`""` = base 目录自身）。
    ///
    /// 兼容三种服务端写法：
    /// 1. 绝对 URL（`http://host/dav/music/a.mp3`）
    /// 2. 绝对路径（`/dav/music/a.mp3`；带 base 前缀则剥掉，不带则视为相对 DAV 根）
    /// 3. 相对路径（`music/a.mp3`）
    static func relativePath(fromHref href: String, basePath: String) -> String? {
        var path = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }

        if let components = URLComponents(string: path), components.scheme != nil {
            path = components.percentEncodedPath
        }
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            path = String(path[..<cut])
        }
        guard let decoded = path.removingPercentEncoding else { return nil }

        var base = basePath
        if !base.hasSuffix("/") { base += "/" }
        let basePrefix = String(base.dropLast())

        var relative = decoded
        if !basePrefix.isEmpty, relative.hasPrefix(basePrefix) {
            let rest = relative.dropFirst(basePrefix.count)
            // 只按「段边界」剥前缀：/dav 不应匹配 /davos
            if rest.isEmpty || rest.hasPrefix("/") { relative = String(rest) }
        }
        while relative.hasPrefix("/") { relative.removeFirst() }
        if relative.hasPrefix("./") { relative.removeFirst(2) }
        return relative
    }

    /// 条目的相对远端路径（唯一实现）：优先从 href 相对 base 反推；
    /// href 不可解析时回落到当前目录 + displayName。
    static func remotePath(for entry: WebDAVEntry, basePath: String, currentPath: String) -> String {
        if let relative = relativePath(fromHref: entry.href, basePath: basePath) {
            return relative
        }
        let parent = trimmedRelativePath(currentPath)
        return parent.isEmpty ? entry.displayName : "\(parent)/\(entry.displayName)"
    }

    /// 去掉首尾斜杠的相对路径（比较「是不是当前目录自身」用）。
    static func trimmedRelativePath(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// 是否可播放音频文件。**扩展名白名单唯一事实源 = `LibraryAudioFormats.allSupported`**，
    /// 这里不得再写第二份列表；目录一律不算（哪怕目录名叫 `Live.mp3`）。
    static func isPlayableAudio(name: String, isDirectory: Bool) -> Bool {
        guard !isDirectory else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return LibraryAudioFormats.allSupported.contains(ext)
    }

    /// 从目录列表里取出可播放音频（保留原顺序，过滤由 UI 决定目录/文件分组）。
    static func audioFiles(in entries: [WebDAVEntry]) -> [WebDAVEntry] {
        entries.filter { isPlayableAudio(name: $0.displayName, isDirectory: $0.isDirectory) }
    }

    // MARK: - 内部

    /// 单段编码：保留 RFC 3986 path segment 允许字符，编码 `/` 与 `%`（防二次编码）。
    private static let segmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/%")
        return set
    }()

    private static func encodeSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? segment
    }

    /// 明文路径 → 已消解 `.` / `..` 的段数组（逃出 base 的 `..` 抛 invalidURL）。
    private static func normalizedSegments(of path: String) throws -> [String] {
        var segments: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".":
                continue
            case "..":
                guard !segments.isEmpty else { throw WebDAVError.invalidURL }
                segments.removeLast()
            default:
                segments.append(String(part))
            }
        }
        return segments
    }
}
