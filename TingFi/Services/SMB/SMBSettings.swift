//
//  SMBSettings.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-1 · 设置与凭据（2026-12-22）。
//
//  口径（用户 2026-12-22 拍板）：
//  - 同一主机多共享 = 多条服务器配置；每台服务器只存地址/共享/用户/域/开关，
//    **绝不存密码**。密码只经 SMBCredentialStore 读写 Keychain（与 WebDAV 同模式，
//    复用 SyncKeychainStoring / SystemKeychainStore，不写第二套 Security 封装）。
//  - requiresEncryption 默认 true（SMB3 加密，用户要求）；旧 JSON 缺字段也按 true 解。
//  - guest 时忽略 username / password / domain，连接密码传空串（SMBClient 负责
//    以 guest 身份登录）。
//  - 本文件不 import AMSMB2、不引用 SMBClient：TingFiMacTests 直接编译它做纯逻辑
//    测试（与 SMBConfiguration.swift 同口径）。
//

import Foundation

// MARK: - 服务器条目

/// 一台 SMB 服务器（一份共享 = 一条配置；**不含密码**）。
struct SMBServer: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// 显示名（列表用）
    var displayName: String
    var host: String
    /// 端口（默认 445）
    var port: Int
    /// 共享名（SMB-1 保存时必填）
    var share: String
    var username: String
    /// 域名（可选；空串 = 不传）
    var domain: String
    /// 访客登录（忽略用户名/密码/域）
    var isGuest: Bool
    /// 要求 SMB3 加密（默认 true；服务器不支持则连接失败）
    var requiresEncryption: Bool
    /// 音乐目录（相对共享根的规范路径；空 = 共享根）
    var rootPath: String

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case host
        case port
        case share
        case username
        case domain
        case isGuest
        case requiresEncryption
        case rootPath
    }

    init(
        id: UUID = UUID(),
        displayName: String,
        host: String,
        port: Int = SMBAddress.defaultPort,
        share: String,
        username: String,
        domain: String = "",
        isGuest: Bool = false,
        requiresEncryption: Bool = true,
        rootPath: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host
        self.port = port
        self.share = share
        self.username = username
        self.domain = domain
        self.isGuest = isGuest
        self.requiresEncryption = requiresEncryption
        self.rootPath = rootPath
    }

    /// 兼容解码：旧版本 JSON 缺的字段回默认值（不把老数据读崩）。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? SMBAddress.defaultPort
        share = try container.decodeIfPresent(String.self, forKey: .share) ?? ""
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        domain = try container.decodeIfPresent(String.self, forKey: .domain) ?? ""
        isGuest = try container.decodeIfPresent(Bool.self, forKey: .isGuest) ?? false
        requiresEncryption = try container.decodeIfPresent(Bool.self, forKey: .requiresEncryption) ?? true
        rootPath = try container.decodeIfPresent(String.self, forKey: .rootPath) ?? ""
    }

    /// 列表副标题：host:port/share。
    var addressSummary: String {
        "\(host):\(port)/\(share)"
    }
}

// MARK: - App 级设置文档

struct SMBSettings: Codable, Equatable, Sendable {
    var servers: [SMBServer]

    private enum CodingKeys: String, CodingKey {
        case servers
    }

    init(servers: [SMBServer] = []) {
        self.servers = servers
    }

    /// 缺字段 / 空文档安全解码。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        servers = try container.decodeIfPresent([SMBServer].self, forKey: .servers) ?? []
    }

    static let empty = SMBSettings()
}

// MARK: - 校验

enum SMBSettingsError: Error, Equatable, Sendable {
    case emptyDisplayName
    case emptyHost
    case invalidHost
    case invalidPort
    case emptyShare
    case invalidShare
    case emptyUsername
    case invalidRootPath
}

enum SMBSettingsValidator {
    /// 连接级校验（列共享 / 登录用）：主机 / 端口 / 非 guest 用户名；不要求共享名。
    static func validateConnection(_ server: SMBServer) -> SMBSettingsError? {
        let host = server.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.isEmpty { return .emptyHost }
        if (try? SMBAddress.normalizeHost(host)) == nil { return .invalidHost }
        if !(1 ... 65535).contains(server.port) { return .invalidPort }
        if !server.isGuest, server.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .emptyUsername
        }
        return nil
    }

    /// 保存前的唯一校验入口（UI 与测试共用）。
    static func validate(_ server: SMBServer) -> SMBSettingsError? {
        if server.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .emptyDisplayName
        }
        if let error = validateConnection(server) { return error }
        let share = server.share.trimmingCharacters(in: .whitespacesAndNewlines)
        if share.isEmpty { return .emptyShare }
        if !SMBShareName.isValid(share) { return .invalidShare }
        if RemoteLibraryRootPath.normalize(server.rootPath) == nil { return .invalidRootPath }
        return nil
    }
}

// MARK: - 设置持久化（UserDefaults）

/// 设置读写入口（UserDefaults 支撑；**不存密码**）。
struct SMBSettingsStore {
    /// key 带 smb 前缀（与 webdav.settings.v1 分开）。
    static let defaultsKey = "smb.settings.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> SMBSettings {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode(SMBSettings.self, from: data)
        else { return .empty }
        return decoded
    }

    func save(_ settings: SMBSettings) throws {
        let data = try JSONEncoder().encode(settings)
        defaults.set(data, forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: .smbSettingsChanged, object: nil)
    }

    /// 契约测试用：当前持久化载荷原文（证明不含密码）。
    func encodedPayload() -> Data? {
        defaults.data(forKey: Self.defaultsKey)
    }
}

// MARK: - 凭据（Keychain）

/// 服务器密码读写。service 固定；account = server UUID（多服务器互不覆盖）。
struct SMBCredentialStore: Sendable {
    /// Keychain service（与 sync / webdav 分开，互不影响）。
    static let keychainService = "com.daxmate.qqplayer.smb"

    private let keychain: any SyncKeychainStoring

    init(keychain: any SyncKeychainStoring = SystemKeychainStore()) {
        self.keychain = keychain
    }

    private func account(for serverID: UUID) -> String {
        serverID.uuidString
    }

    func savePassword(_ password: String, for serverID: UUID) throws {
        try keychain.saveData(
            Data(password.utf8),
            service: Self.keychainService,
            account: account(for: serverID)
        )
    }

    func loadPassword(for serverID: UUID) throws -> String? {
        guard let data = try keychain.loadData(
            service: Self.keychainService,
            account: account(for: serverID)
        ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deletePassword(for serverID: UUID) throws {
        try keychain.deleteData(
            service: Self.keychainService,
            account: account(for: serverID)
        )
    }

    /// 本次连接实际使用的密码：
    /// - guest：恒空串（忽略输入与 Keychain）；
    /// - 新输入非空：用新输入（不读 Keychain）；
    /// - 否则回退已存凭据；读不到 = 空串。
    func resolvedPassword(input: String, for server: SMBServer) -> String {
        if server.isGuest { return "" }
        if !input.isEmpty { return input }
        return (try? loadPassword(for: server.id)) ?? nil ?? ""
    }
}

// MARK: - 连接配置映射

extension SMBServer {
    /// SMBServer → SMBConnectionConfiguration（复用 SMB-0；requiresEncryption 透传）。
    /// guest 时 username / domain 传空（SMBClient 以 guest 身份登录）。
    func makeConnectionConfiguration() throws -> SMBConnectionConfiguration {
        try SMBConnectionConfiguration(
            host: host,
            port: port,
            share: share,
            username: isGuest ? "" : username,
            domain: isGuest ? "" : domain,
            isGuest: isGuest,
            requiresEncryption: requiresEncryption
        )
    }

    /// guest 时密码传空串；否则原样传（密码由调用方从 Keychain / 输入取得）。
    func effectivePassword(_ password: String) -> String {
        isGuest ? "" : password
    }
}
