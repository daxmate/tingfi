//
//  SMBConfiguration.swift
//  TingFi
//
//  网络曲库 SMB 批次 M0 · 地址解析与连接配置纯逻辑（2026-12-22）。
//
//  口径（用户 2026-12-22 拍板）：
//  - 双端共用 AMSMB2；地址认证 = 拆分表单 + 支持粘贴 smb:// 自动解析；同一主机多共享 =
//    多条服务器配置（下一批实现）。
//  - 本文件只放纯 Foundation 逻辑（地址 / 共享名 / 路径 / 两种数据形状 / 错误枚举），
//    不 import AMSMB2 —— TingFiMacTests 直接编译它做纯逻辑测试，不需要链接动态库。
//  - **不持久化密码**：SMBAddress 里的 password 只是粘贴 URL 时的解析结果，调用方须当场
//    转存 Keychain / 安全输入框，不得写进设置 JSON 或日志。
//  - 路径一律传「明文相对共享根」：/ 分隔、无首尾斜杠、空串 = 共享根；拒绝 ..。
//    （AMSMB2 / libsmb2 内部用 / 分隔并自行 canonical 去首尾斜杠。）
//

import Foundation

// MARK: - 地址解析错误

/// 地址 / 共享名 / 路径校验失败。文案暂用英文（下一批统一 i18n）。
enum SMBAddressError: Error, Equatable, Sendable {
    case emptyHost
    case unsupportedScheme(String)
    case invalidHost(String)
    case invalidPort(String)
    case invalidShareName(String)
    case invalidPath(String)
}

extension SMBAddressError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .emptyHost:
            return "The server address is missing a host name."
        case .unsupportedScheme(let scheme):
            return "The address uses an unsupported scheme \"\(scheme)\". Use smb:// or a host name."
        case .invalidHost(let host):
            return "The host name \"\(host)\" is not valid."
        case .invalidPort(let port):
            return "The port \"\(port)\" is not valid. Use a number between 1 and 65535."
        case .invalidShareName(let name):
            return "The share name \"\(name)\" is not valid."
        case .invalidPath(let path):
            return "The path \"\(path)\" is not valid."
        }
    }
}

// MARK: - 共享名

/// SMB 共享名校验（单段，不含 / 与 \\，UTF-8 不超过 80 字节）。
enum SMBShareName {
    /// MS-SMB2 的 ShareName 上限（80 字节）。
    static let maxLength = 80

    static func isValid(_ raw: String) -> Bool {
        (try? normalized(raw)) != nil
    }

    static func normalized(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= maxLength, name != ".", name != ".." else {
            throw SMBAddressError.invalidShareName(raw)
        }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let invalid = name.unicodeScalars.contains { scalar in
            forbidden.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
        }
        guard !invalid else { throw SMBAddressError.invalidShareName(raw) }
        return name
    }
}

// MARK: - 地址

/// 解析后的 SMB 地址。
///
/// 支持粘贴的写法（Windows / libsmb2 风格）：
///     smb://[domain;][user[:password]@]host[:port][/share[/path]]
/// 也接受不带 scheme 的裸 host（可带 :port / share / path）。
/// 解析结果里的 password 仅供调用方当场转入安全存储，**不得持久化**。
struct SMBAddress: Equatable, Sendable {
    static let defaultPort = 445

    let host: String
    let port: Int
    /// 共享名（nil = 地址里没写共享，例如只给了 host，供「先登录再列共享」用）
    let share: String?
    /// 相对共享根的明文路径（"" = 共享根；无首尾斜杠；/ 分隔）
    let path: String
    /// 从 userinfo 解析出的用户名（无 userinfo 或为空 = nil）
    let username: String?
    /// 从 domain;user / domain\user 解析出的域（无 = nil）
    let domain: String?
    /// 从 smb://user:password@host 解析出的明文密码（仅粘贴解析；不得持久化）
    let password: String?

    init(
        host: String,
        port: Int = SMBAddress.defaultPort,
        share: String? = nil,
        path: String = "",
        username: String? = nil,
        domain: String? = nil,
        password: String? = nil
    ) throws {
        let normalizedHost = try Self.normalizeHost(host)
        guard (1 ... 65535).contains(port) else {
            throw SMBAddressError.invalidPort(String(port))
        }
        self.host = normalizedHost
        self.port = port
        self.share = try share.map { try SMBShareName.normalized($0) }
        self.path = try Self.normalizedRelativePath(path)
        self.username = Self.trimmedOrNil(username)
        self.domain = Self.trimmedOrNil(domain)
        self.password = password
    }

    // MARK: 解析

    /// 解析粘贴的 smb:// URL 或裸 host 字符串。
    static func parse(_ raw: String) throws -> SMBAddress {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SMBAddressError.emptyHost }

        var rest: String
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
            guard scheme == "smb" else { throw SMBAddressError.unsupportedScheme(scheme) }
            rest = String(trimmed[schemeRange.upperBound...])
        } else {
            rest = trimmed
        }
        if let cut = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            rest = String(rest[..<cut])
        }
        guard !rest.isEmpty else { throw SMBAddressError.emptyHost }

        // 路径分隔符只在 host 起点之后找：userinfo 里允许 domain\user（反斜杠不是分隔符）。
        let hostStart = rest.lastIndex(of: "@").map { rest.index(after: $0) } ?? rest.startIndex
        let splitIndex = rest[hostStart...].firstIndex(where: { $0 == "/" || $0 == "\\" })
        let authority = splitIndex.map { String(rest[..<$0]) } ?? rest
        let rawPath = splitIndex.map { String(rest[rest.index(after: $0)...]) } ?? ""
        guard !authority.isEmpty else { throw SMBAddressError.emptyHost }

        let credentials = parseUserInfo(authority)
        let hostPort = try parseHostPort(credentials.hostPort)

        // URL 路径只解码一次；之后交给 normalizedRelativePath 按明文处理（不二次解码）。
        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        var segments = try pathSegments(decodedPath)
        var share: String?
        if let first = segments.first {
            share = try SMBShareName.normalized(first)
            segments.removeFirst()
        }
        return try SMBAddress(
            host: hostPort.host,
            port: hostPort.port,
            share: share,
            path: segments.joined(separator: "/"),
            username: credentials.username,
            domain: credentials.domain,
            password: credentials.password
        )
    }

    // MARK: 规则（单一事实源）

    /// host 规范化：去空白、小写、剥掉误粘贴的方括号；拒绝空白 / 分隔符 / 控制字符。
    static func normalizeHost(_ raw: String) throws -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty else { throw SMBAddressError.emptyHost }
        let forbidden = CharacterSet(charactersIn: "/\\@;?#")
        let invalid = host.unicodeScalars.contains { scalar in
            forbidden.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
        }
        guard !invalid else { throw SMBAddressError.invalidHost(raw) }
        return host
    }

    /// 明文相对路径规范化：/ 与 \\ 都当分隔符、丢空段与 .、拒绝 .. 与控制字符。
    static func normalizedRelativePath(_ path: String) throws -> String {
        try pathSegments(path).joined(separator: "/")
    }

    // MARK: 私有解析

    private struct ParsedUserInfo {
        let hostPort: String
        let username: String?
        let domain: String?
        let password: String?
    }

    private static func parseUserInfo(_ authority: String) -> ParsedUserInfo {
        guard let at = authority.lastIndex(of: "@") else {
            return ParsedUserInfo(hostPort: authority, username: nil, domain: nil, password: nil)
        }
        let info = String(authority[..<at])
        let hostPort = String(authority[authority.index(after: at)...])
        var userPart = info
        var password: String?
        if let colon = info.firstIndex(of: ":") {
            userPart = String(info[..<colon])
            password = String(info[info.index(after: colon)...])
        }
        var domain: String?
        var username: String?
        if let semicolon = userPart.firstIndex(of: ";") {
            domain = String(userPart[..<semicolon])
            username = String(userPart[userPart.index(after: semicolon)...])
        } else if let backslash = userPart.firstIndex(of: "\\") {
            domain = String(userPart[..<backslash])
            username = String(userPart[userPart.index(after: backslash)...])
        } else {
            username = userPart
        }
        return ParsedUserInfo(
            hostPort: hostPort,
            username: trimmedOrNil(username?.removingPercentEncoding ?? username),
            domain: trimmedOrNil(domain?.removingPercentEncoding ?? domain),
            password: password?.removingPercentEncoding ?? password
        )
    }

    private static func parseHostPort(_ hostPort: String) throws -> (host: String, port: Int) {
        guard !hostPort.isEmpty else { throw SMBAddressError.emptyHost }
        if hostPort.hasPrefix("[") {
            guard let closing = hostPort.firstIndex(of: "]") else {
                throw SMBAddressError.invalidHost(hostPort)
            }
            let host = String(hostPort[hostPort.index(after: hostPort.startIndex) ..< closing])
            let suffix = hostPort[hostPort.index(after: closing)...]
            if suffix.isEmpty { return (host, defaultPort) }
            guard suffix.hasPrefix(":") else { throw SMBAddressError.invalidHost(hostPort) }
            return (host, try parsePort(String(suffix.dropFirst())))
        }
        let colonCount = hostPort.reduce(into: 0) { count, character in
            if character == ":" { count += 1 }
        }
        if colonCount > 1 {
            // 裸 IPv6 字面量（无端口）；带端口必须写 [addr]:port。
            return (hostPort, defaultPort)
        }
        if let colon = hostPort.lastIndex(of: ":") {
            let host = String(hostPort[..<colon])
            return (host, try parsePort(String(hostPort[hostPort.index(after: colon)...])))
        }
        return (hostPort, defaultPort)
    }

    private static func parsePort(_ raw: String) throws -> Int {
        guard let value = Int(raw), String(value) == raw, (1 ... 65535).contains(value) else {
            throw SMBAddressError.invalidPort(raw)
        }
        return value
    }

    private static func pathSegments(_ path: String) throws -> [String] {
        var result: [String] = []
        for piece in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            let segment = String(piece)
            if segment == "." { continue }
            guard segment != ".." else { throw SMBAddressError.invalidPath(path) }
            let hasControl = segment.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            guard !hasControl else { throw SMBAddressError.invalidPath(path) }
            result.append(segment)
        }
        return result
    }

    private static func trimmedOrNil(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - 连接配置（不含密码）

/// SMB 连接配置（设置页拆分表单的落盘形状；**不存密码**）。
/// 密码由调用方单独传给 SMBClient（下一批从 Keychain 取）。
struct SMBConnectionConfiguration: Equatable, Sendable {
    static let defaultTimeout: TimeInterval = 30

    let host: String
    let port: Int
    /// nil = 还没选共享（先 listShares 再让用户选）
    let share: String?
    let username: String
    let domain: String
    /// guest 开关（为 true 时忽略 username/password，按 guest 匿名登录）
    let isGuest: Bool
    /// 要求 SMB3 加密（AMSMB2 connectShare(encrypted:)；服务器不支持则连接失败）
    let requiresEncryption: Bool
    /// 单次 SMB 操作超时（秒；<= 0 表示交给底层默认/不设限）
    let timeout: TimeInterval

    init(
        host: String,
        port: Int = SMBAddress.defaultPort,
        share: String? = nil,
        username: String = "",
        domain: String = "",
        isGuest: Bool = false,
        requiresEncryption: Bool = false,
        timeout: TimeInterval = SMBConnectionConfiguration.defaultTimeout
    ) throws {
        let trimmedShare = share?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedShare = (trimmedShare?.isEmpty ?? true) ? nil : trimmedShare
        let address = try SMBAddress(host: host, port: port, share: normalizedShare)
        self.host = address.host
        self.port = address.port
        self.share = address.share
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.domain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isGuest = isGuest
        self.requiresEncryption = requiresEncryption
        self.timeout = timeout
    }

    /// 从粘贴解析结果构造（share 可空；粘贴 URL 里的用户名/域带过来，密码另行传入）。
    init(
        address: SMBAddress,
        isGuest: Bool = false,
        requiresEncryption: Bool = false,
        timeout: TimeInterval = SMBConnectionConfiguration.defaultTimeout
    ) throws {
        try self.init(
            host: address.host,
            port: address.port,
            share: address.share,
            username: address.username ?? "",
            domain: address.domain ?? "",
            isGuest: isGuest,
            requiresEncryption: requiresEncryption,
            timeout: timeout
        )
    }
}

// MARK: - 数据形状

/// 服务器共享（listShares 结果）。
struct SMBShare: Equatable, Hashable, Sendable, Identifiable {
    let name: String
    var comment: String?

    var id: String { name }
}

/// 目录条目（独立于 WebDAVEntry：SMB 没有 href / MIME；下一批在边界处适配成通用形状）。
struct SMBEntry: Equatable, Sendable, Identifiable {
    let name: String
    let isDirectory: Bool
    let size: Int64?
    let modifiedDate: Date?

    var id: String { name }

    /// 列表展示顺序：目录优先，其次按名称本地化排序（与 WebDAVEntry.displaySorted 同口径）。
    static func displaySorted(_ entries: [SMBEntry]) -> [SMBEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order == .orderedSame { return lhs.name < rhs.name }
            return order == .orderedAscending
        }
    }
}

// MARK: - 错误

/// SMB 失败原因（下一批 UI 文案 / 重试策略用）。文案暂用英文。
enum SMBError: Error, Equatable, Sendable {
    case invalidAddress
    case invalidArgument
    case missingShare
    /// 认证失败：用户名/密码/域错误、账号禁用或过期
    case authenticationFailed
    /// 认证通过但无权访问该共享/路径
    case accessDenied
    /// 无此共享（STATUS_BAD_NETWORK_NAME）
    case shareNotFound
    /// 共享内路径不存在
    case notFound
    /// 目标已存在（改名 / 创建时同名冲突，STATUS_OBJECT_NAME_COLLISION）
    case nameCollision
    case timeout
    /// 取消（Task 取消 / progress 返回 false）
    case cancelled
    /// 主机不可达 / 端口被拒 / 连接被服务器断开
    case connectionFailed
    case notConnected
    /// 操作或加密不被服务器支持（encrypted: true 时常见于服务器不支持 SMB3 加密）
    case notSupported
    /// 其它 SMB/POSIX 层失败（携带 errno）
    case ioFailure(Int32)
    case unknown(String)
}

extension SMBError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "The server address is not valid."
        case .invalidArgument:
            return "The request is not valid."
        case .missingShare:
            return "Choose a share before connecting."
        case .authenticationFailed:
            return "The server rejected the username or password."
        case .accessDenied:
            return "You do not have permission to open this share or folder."
        case .shareNotFound:
            return "This share does not exist on the server."
        case .notFound:
            return "This folder or file no longer exists on the server."
        case .nameCollision:
            return "A file with the same name already exists."
        case .timeout:
            return "The server did not respond in time."
        case .cancelled:
            return "The operation was cancelled."
        case .connectionFailed:
            return "Could not connect to the server. Check the address and your network."
        case .notConnected:
            return "The connection to the server was closed."
        case .notSupported:
            return "The server does not support this operation. It may not support SMB3 encryption."
        case .ioFailure:
            return "The server could not complete the file operation."
        case .unknown:
            return "The SMB request failed."
        }
    }
}

extension SMBError {
    /// 把 AMSMB2 / libsmb2 / Foundation 的错误统一映射为 SMBError（唯一映射入口）。
    ///
    /// AMSMB2 抛出两类 POSIXError：
    /// - 带 NTSTATUS 文案（"Error 0xXXXXXXXX: ..."）：按十六进制状态码精确分类；
    /// - 纯 errno（传输层失败）：按 POSIX 错误码分类。
    static func map(_ error: any Error) -> SMBError {
        if let smbError = error as? SMBError { return smbError }
        if error is CancellationError { return .cancelled }
        if let addressError = error as? SMBAddressError {
            if case .invalidPath = addressError { return .invalidArgument }
            return .invalidAddress
        }
        if let posix = error as? POSIXError {
            if let message = posix.userInfo[NSLocalizedDescriptionKey] as? String,
               let status = ntStatus(fromMessage: message) {
                return map(status: status)
            }
            return map(posixCode: posix.code)
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            if let status = ntStatus(fromMessage: nsError.localizedDescription) {
                return map(status: status)
            }
            return map(posixCode: POSIXErrorCode(rawValue: Int32(nsError.code)) ?? .EIO)
        }
        return .unknown(nsError.localizedDescription)
    }

    private static func ntStatus(fromMessage message: String) -> UInt32? {
        guard let range = message.range(of: "0x", options: [.caseInsensitive]) else { return nil }
        let hex = message[range.upperBound...].prefix(8)
        guard hex.count == 8 else { return nil }
        return UInt32(hex, radix: 16)
    }

    private static func map(status: UInt32) -> SMBError {
        switch status {
        case 0xC000_005F, // NO_SUCH_LOGON_SESSION
             0xC000_0064, // NO_SUCH_USER
             0xC000_006A, // WRONG_PASSWORD
             0xC000_006D, // LOGON_FAILURE
             0xC000_006E, // ACCOUNT_RESTRICTION
             0xC000_006F, // INVALID_LOGON_HOURS
             0xC000_0070, // INVALID_WORKSTATION
             0xC000_0071, // PASSWORD_EXPIRED
             0xC000_0072: // ACCOUNT_DISABLED
            return .authenticationFailed
        case 0xC000_0022, // ACCESS_DENIED
             0xC000_00CA: // NETWORK_ACCESS_DENIED
            return .accessDenied
        case 0xC000_00CC: // BAD_NETWORK_NAME
            return .shareNotFound
        case 0xC000_0034, // OBJECT_NAME_NOT_FOUND
             0xC000_003A: // OBJECT_PATH_NOT_FOUND
            return .notFound
        case 0xC000_0035: // OBJECT_NAME_COLLISION
            return .nameCollision
        case 0xC000_00B5: // IO_TIMEOUT
            return .timeout
        case 0xC000_0120: // CANCELLED
            return .cancelled
        case 0xC000_00BB: // NOT_SUPPORTED
            return .notSupported
        case 0xC000_00C9, // NETWORK_NAME_DELETED
             0xC000_013C, // REMOTE_DISCONNECT
             0xC000_0203, // USER_SESSION_DELETED
             0xC000_020C, // CONNECTION_DISCONNECTED
             0xC000_020D, // CONNECTION_RESET
             0xC000_0241: // CONNECTION_ABORTED
            return .connectionFailed
        default:
            return .unknown("SMB status 0x\(String(status, radix: 16, uppercase: true))")
        }
    }

    private static func map(posixCode code: POSIXErrorCode) -> SMBError {
        switch code {
        case .ECONNREFUSED:
            // libsmb2 把 STATUS_LOGON_FAILURE 也映射成 ECONNREFUSED；带 NTSTATUS 文案的
            // 已在上面的 map(status:) 分流，这里只剩「TCP 被拒」这类传输层失败。
            return .connectionFailed
        case .EACCES, .EPERM:
            return .accessDenied
        case .ENOENT:
            return .notFound
        case .EEXIST:
            return .nameCollision
        case .ETIMEDOUT:
            return .timeout
        case .ECANCELED:
            return .cancelled
        case .ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ENETUNREACH, .EHOSTUNREACH:
            return .connectionFailed
        case .EINVAL, .EOPNOTSUPP:
            return .notSupported
        default:
            return .ioFailure(code.rawValue)
        }
    }
}
