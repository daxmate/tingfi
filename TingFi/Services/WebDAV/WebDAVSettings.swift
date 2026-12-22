//
//  WebDAVSettings.swift
//  TingFi
//
//  网络曲库 T1 一期 · WebDAV 设置与凭据（2026-12-11）。
//
//  口径（用户 2026-12-10 拍板）：
//  - 一期只读浏览，不入库；播放 = 下载到本机缓存再走既有路由。
//  - 凭据只进 Keychain，绝不进 UserDefaults / 日志。
//  - 缓冲区上限与「离线保留」是 App 级设置（多服务器共用一份缓存额度）；
//    服务器条目只放「地址 / 显示名 / 用户名 / 是否允许不安全 HTTP / 入库根目录」。
//  - 不安全 HTTP 默认拒绝，必须服务器条目显式打开开关才允许（设置页有警告文案）。
//  - 入库根目录（libraryRootPath，2026-12-22）：相对服务器根的规范路径；空 = 未启用入库。
//    只纳入该目录（含子目录）下的音频文件，避免把整个服务器根都扫进曲库。
//
//  形状约束：
//  - 本文件没有任何 password 字段：密码只经 WebDAVCredentialStore 读写 Keychain，
//    设置编码产物里不可能出现密码（契约测试锁死）。
//  - Keychain 复用同步层的 `SyncKeychainStoring` 协议与 `SystemKeychainStore` 实现
//    （同一套 kSecClassGenericPassword 风格，不写第二套 Security 封装）。
//

import Foundation

// MARK: - 服务器条目

/// 一台 WebDAV 服务器（**不含密码**）。
struct WebDAVServer: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// 显示名（列表 / 播放来源提示用）
    var displayName: String
    /// 用户输入的根地址（保存原文；使用时再规范化）
    var serverURL: String
    var username: String
    /// 允许 http://（默认 false；UI 必须显式打开并展示警告）
    var allowInsecureHTTP: Bool
    /// 信任自签名证书（仅对这一台服务器生效；默认 false）
    var trustSelfSignedCertificate: Bool
    /// 入库根目录（相对服务器根的规范路径；空 = 未启用入库）
    var libraryRootPath: String
    /// 音乐目录（侧栏点开直达的起始目录；相对服务器根的规范路径；空 = 服务器根）
    var rootPath: String

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case serverURL
        case username
        case allowInsecureHTTP
        case trustSelfSignedCertificate
        case libraryRootPath
        case rootPath
    }

    init(
        id: UUID = UUID(),
        displayName: String,
        serverURL: String,
        username: String,
        allowInsecureHTTP: Bool = false,
        trustSelfSignedCertificate: Bool = false,
        libraryRootPath: String = "",
        rootPath: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.serverURL = serverURL
        self.username = username
        self.allowInsecureHTTP = allowInsecureHTTP
        self.trustSelfSignedCertificate = trustSelfSignedCertificate
        self.libraryRootPath = libraryRootPath
        self.rootPath = rootPath
    }

    /// 旧版本 JSON 没有 trustSelfSignedCertificate 字段 → 默认 false（向后兼容）。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        serverURL = try container.decode(String.self, forKey: .serverURL)
        username = try container.decode(String.self, forKey: .username)
        allowInsecureHTTP = try container.decodeIfPresent(Bool.self, forKey: .allowInsecureHTTP) ?? false
        trustSelfSignedCertificate = try container.decodeIfPresent(
            Bool.self,
            forKey: .trustSelfSignedCertificate
        ) ?? false
        libraryRootPath = try container.decodeIfPresent(String.self, forKey: .libraryRootPath) ?? ""
        rootPath = try container.decodeIfPresent(String.self, forKey: .rootPath) ?? ""
    }
}

// MARK: - App 级设置

/// WebDAV 设置文档（多服务器 + 共用缓存额度）。
struct WebDAVSettings: Codable, Equatable, Sendable {
    /// 默认缓存上限 = 2GB（设置页可调 1/2/5/10GB）。
    static let defaultCacheLimitBytes: Int64 = 2 * 1024 * 1024 * 1024

    var servers: [WebDAVServer]
    /// 缓存总上限（字节）
    var cacheLimitBytes: Int64
    /// 新下载条目默认「离线保留」（永不淘汰；可在浏览器逐条切换）
    var offlineRetain: Bool

    init(
        servers: [WebDAVServer] = [],
        cacheLimitBytes: Int64 = WebDAVSettings.defaultCacheLimitBytes,
        offlineRetain: Bool = false
    ) {
        self.servers = servers
        self.cacheLimitBytes = cacheLimitBytes
        self.offlineRetain = offlineRetain
    }

    /// 旧版本 / 缺字段时安全解码（新增字段不能把老数据读崩）。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        servers = try container.decodeIfPresent([WebDAVServer].self, forKey: .servers) ?? []
        let limit = try container.decodeIfPresent(Int64.self, forKey: .cacheLimitBytes)
        cacheLimitBytes = limit ?? Self.defaultCacheLimitBytes
        offlineRetain = try container.decodeIfPresent(Bool.self, forKey: .offlineRetain) ?? false
    }

    static let empty = WebDAVSettings()
}

/// 缓存上限档位（设置页 Picker；字节值为唯一来源）。
enum WebDAVCacheLimit: Int64, CaseIterable, Identifiable, Sendable {
    case oneGB = 1_073_741_824
    case twoGB = 2_147_483_648
    case fiveGB = 5_368_709_120
    case tenGB = 10_737_418_240

    var id: Int64 { rawValue }
    var bytes: Int64 { rawValue }

    /// 从任意字节数就近取档（未知值回退默认 2GB）。
    static func nearest(to bytes: Int64) -> WebDAVCacheLimit {
        allCases.min(by: { abs($0.rawValue - bytes) < abs($1.rawValue - bytes) }) ?? .twoGB
    }
}

// MARK: - 校验

enum WebDAVSettingsError: Error, Equatable, Sendable {
    case emptyDisplayName
    case invalidURL
    case insecureHTTPNotAllowed
    case invalidLibraryRootPath
    case invalidRootPath
}

enum WebDAVSettingsValidator {
    /// 保存前的唯一校验入口（UI 与测试共用）。
    static func validate(_ server: WebDAVServer) -> WebDAVSettingsError? {
        if server.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .emptyDisplayName
        }
        guard let url = try? WebDAVPath.normalizeBaseURL(server.serverURL) else {
            return .invalidURL
        }
        if url.scheme?.lowercased() == "http", !server.allowInsecureHTTP {
            return .insecureHTTPNotAllowed
        }
        if WebDAVLibraryRoot.normalize(server.libraryRootPath) == nil {
            return .invalidLibraryRootPath
        }
        if RemoteLibraryRootPath.normalize(server.rootPath) == nil {
            return .invalidRootPath
        }
        return nil
    }

    /// 校验通过后交给客户端 / 下载器的规范化配置。
    static func makeConfig(_ server: WebDAVServer) throws -> WebDAVConfig {
        if let error = validate(server) { throw error }
        return try WebDAVConfig(
            rawBaseURL: server.serverURL,
            username: server.username,
            trustSelfSignedCertificate: server.trustSelfSignedCertificate
        )
    }
}

// MARK: - 设置持久化（UserDefaults）

/// 设置读写入口（UserDefaults 支撑；**不存密码**）。
struct WebDAVSettingsStore {
    static let defaultsKey = "webdav.settings.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> WebDAVSettings {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode(WebDAVSettings.self, from: data)
        else { return .empty }
        // 上限至少 1GB，防手改 plist 成 0 导致「永远清空缓存」。
        var settings = decoded
        settings.cacheLimitBytes = max(settings.cacheLimitBytes, WebDAVCacheLimit.oneGB.bytes)
        return settings
    }

    func save(_ settings: WebDAVSettings) throws {
        let data = try JSONEncoder().encode(settings)
        defaults.set(data, forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: .webdavSettingsChanged, object: nil)
    }

    /// 契约测试用：当前持久化载荷原文（证明不含密码）。
    func encodedPayload() -> Data? {
        defaults.data(forKey: Self.defaultsKey)
    }
}

// MARK: - 凭据（Keychain）

/// 服务器密码读写。service 固定；account = server UUID（多服务器互不覆盖）。
struct WebDAVCredentialStore: Sendable {
    /// Keychain service（与同步身份的 `com.daxmate.qqplayer.sync` 分开，互不影响）。
    static let keychainService = "com.daxmate.qqplayer.webdav"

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
}
