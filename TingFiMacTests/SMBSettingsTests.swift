//
//  SMBSettingsTests.swift
//  TingFiMacTests
//
//  网络曲库 SMB 批次 SMB-1 · 设置 / 凭据 / 映射纯逻辑与 IO 防回归（2026-12-22）。
//
//  TingFiMacTests 直接编译所需生产源码（不链接 App target）⇒ 无 @testable import。
//  覆盖：
//  ① SMBServer 默认值（端口 445 / requiresEncryption 默认 true）与摘要
//  ② 设置落盘字段、编码产物无密码、往返一致
//  ③ 旧 JSON 兼容（缺字段回默认；坏 JSON → 空设置）
//  ④ Keychain mock save / load / delete（service / account 固定；互不覆盖）
//  ⑤ 连接映射（guest 忽略用户名·域·密码；requiresEncryption 透传）
//  ⑥ 校验（显示名 / 主机 / 端口 / 共享 / 用户名，guest 例外）
//  ⑦ SMBStrings 的 key 在 8 个 lproj 全部存在且非空
//

import Foundation
import os
import Testing

// MARK: - 测试支撑

/// 内存 Keychain（测试 service 隔离，**不碰真实 Keychain**）。
private struct SMBTestKeychain: SyncKeychainStoring {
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

    func storedKeys() -> Set<String> {
        box.withLock { Set($0.keys) }
    }

    private static func key(_ service: String, _ account: String) -> String {
        "\(service)|\(account)"
    }
}

// MARK: - ① 默认值

struct SMBServerDefaultsTests {
    @Test("默认值：端口 445、域空、非 guest、requiresEncryption 默认 true")
    func defaults() {
        let server = SMBServer(displayName: "NAS", host: "nas.local", share: "Music", username: "alice")
        #expect(server.port == 445)
        #expect(server.domain.isEmpty)
        #expect(!server.isGuest)
        #expect(server.requiresEncryption)
        #expect(server.rootPath.isEmpty)
        #expect(server.addressSummary == "nas.local:445/Music")
    }
}

// MARK: - ② 持久化 / 无密码

struct SMBSettingsStoreTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "smb.tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test("保存 → 加载往返一致；落盘字段齐全且无 password 字段")
    func roundTripAndPersistedFields() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SMBSettingsStore(defaults: defaults)
        #expect(SMBSettingsStore.defaultsKey.hasPrefix("smb"))
        #expect(store.load() == .empty)

        let first = SMBServer(
            displayName: "Home NAS",
            host: "nas.local",
            port: 4450,
            share: "Music",
            username: "alice",
            domain: "WORKGROUP",
            isGuest: false,
            requiresEncryption: true,
            rootPath: "musics"
        )
        let second = SMBServer(
            displayName: "Guest Share",
            host: "192.168.1.20",
            share: "Public",
            username: "",
            isGuest: true,
            requiresEncryption: false
        )
        let document = SMBSettings(servers: [first, second])
        try store.save(document)
        #expect(store.load() == document)

        let payload = try #require(store.encodedPayload())
        let root = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let servers = try #require(root["servers"] as? [[String: Any]])
        #expect(servers.count == 2)

        let storedFirst = try #require(servers.first)
        #expect(storedFirst["displayName"] as? String == "Home NAS")
        #expect(storedFirst["host"] as? String == "nas.local")
        #expect(storedFirst["port"] as? Int == 4450)
        #expect(storedFirst["share"] as? String == "Music")
        #expect(storedFirst["username"] as? String == "alice")
        #expect(storedFirst["domain"] as? String == "WORKGROUP")
        #expect(storedFirst["isGuest"] as? Bool == false)
        #expect(storedFirst["requiresEncryption"] as? Bool == true)
        #expect(storedFirst["rootPath"] as? String == "musics")

        let storedSecond = try #require(servers.last)
        #expect(storedSecond["isGuest"] as? Bool == true)
        #expect(storedSecond["requiresEncryption"] as? Bool == false)

        let expectedKeys: Set<String> = [
            "id", "displayName", "host", "port", "share", "username", "domain", "isGuest", "requiresEncryption",
            "rootPath",
        ]
        for server in servers {
            #expect(Set(server.keys) == expectedKeys)
            #expect(!server.keys.contains("password"))
        }
    }

    @Test("编码产物绝不含密码（密码只在 mock Keychain 里；明文不出现）")
    func encodingNeverContainsPassword() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = SMBTestKeychain()
        let credentials = SMBCredentialStore(keychain: keychain)
        let server = SMBServer(displayName: "NAS", host: "nas.local", share: "Music", username: "alice")
        let secret = "s3cr3t-\(UUID().uuidString)"
        try credentials.savePassword(secret, for: server.id)

        let store = SMBSettingsStore(defaults: defaults)
        try store.save(SMBSettings(servers: [server]))

        let payload = try #require(store.encodedPayload())
        let raw = String(bytes: payload, encoding: .utf8) ?? ""
        #expect(!raw.contains(secret))
        #expect(!raw.lowercased().contains("password"))
        #expect(try credentials.loadPassword(for: server.id) == secret)
        #expect(store.load() == SMBSettings(servers: [server]))
    }

    @Test("旧 JSON 兼容：缺字段回默认值；空文档 / 坏 JSON 返回空设置")
    func legacyJSONCompatibility() throws {
        let legacy = """
        {"servers":[{"id":"11111111-1111-1111-1111-111111111111","displayName":"Old NAS","host":"old.local","share":"Music","username":"bob"}]}
        """
        let document = try JSONDecoder().decode(SMBSettings.self, from: Data(legacy.utf8))
        let server = try #require(document.servers.first)
        #expect(server.id.uuidString == "11111111-1111-1111-1111-111111111111")
        #expect(server.displayName == "Old NAS")
        #expect(server.host == "old.local")
        #expect(server.port == 445)
        #expect(server.domain.isEmpty)
        #expect(!server.isGuest)
        #expect(server.requiresEncryption)
        #expect(server.rootPath.isEmpty)

        #expect(try JSONDecoder().decode(SMBSettings.self, from: Data("{}".utf8)) == .empty)

        let noID = """
        {"servers":[{"displayName":"No ID","host":"nas.local"}]}
        """
        let noIDDocument = try JSONDecoder().decode(SMBSettings.self, from: Data(noID.utf8))
        #expect(noIDDocument.servers.count == 1)
        #expect(noIDDocument.servers[0].share.isEmpty)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: SMBSettingsStore.defaultsKey)
        #expect(SMBSettingsStore(defaults: defaults).load() == .empty)
    }
}

// MARK: - ④ Keychain / 密码解析

struct SMBCredentialStoreTests {
    @Test("Keychain mock：save / load / delete；service 与 account 固定；多服务器互不覆盖")
    func saveLoadDelete() throws {
        #expect(SMBCredentialStore.keychainService == "com.daxmate.qqplayer.smb")
        let keychain = SMBTestKeychain()
        let credentials = SMBCredentialStore(keychain: keychain)
        let first = UUID()
        let second = UUID()

        #expect(try credentials.loadPassword(for: first) == nil)
        try credentials.savePassword("one", for: first)
        try credentials.savePassword("two", for: second)
        #expect(try credentials.loadPassword(for: first) == "one")
        #expect(try credentials.loadPassword(for: second) == "two")
        #expect(
            keychain.storedKeys() == [
                "com.daxmate.qqplayer.smb|\(first.uuidString)",
                "com.daxmate.qqplayer.smb|\(second.uuidString)",
            ]
        )

        try credentials.savePassword("one-new", for: first)
        #expect(try credentials.loadPassword(for: first) == "one-new")

        try credentials.deletePassword(for: first)
        #expect(try credentials.loadPassword(for: first) == nil)
        #expect(try credentials.loadPassword(for: second) == "two")
        try credentials.deletePassword(for: first) // 幂等
    }

    @Test("resolvedPassword：guest 恒空；新输入优先；空输入回退已存凭据")
    func resolvedPassword() throws {
        let keychain = SMBTestKeychain()
        let credentials = SMBCredentialStore(keychain: keychain)
        let server = SMBServer(displayName: "NAS", host: "nas.local", share: "Music", username: "alice")
        try credentials.savePassword("stored", for: server.id)

        #expect(credentials.resolvedPassword(input: "", for: server) == "stored")
        #expect(credentials.resolvedPassword(input: "typed", for: server) == "typed")

        let guest = SMBServer(
            id: server.id,
            displayName: "Guest",
            host: "nas.local",
            share: "Music",
            username: "",
            isGuest: true
        )
        #expect(credentials.resolvedPassword(input: "typed", for: guest).isEmpty)
        #expect(credentials.resolvedPassword(input: "", for: guest).isEmpty)

        let missing = SMBServer(displayName: "New", host: "nas.local", share: "Music", username: "alice")
        #expect(credentials.resolvedPassword(input: "", for: missing).isEmpty)
    }
}

// MARK: - ⑤ 连接配置映射

struct SMBConnectionMappingTests {
    @Test("SMBServer → SMBConnectionConfiguration：字段透传 + requiresEncryption 透传")
    func mapsAccountServer() throws {
        let server = SMBServer(
            displayName: "NAS",
            host: "NAS.Local",
            port: 4450,
            share: "Music",
            username: " alice ",
            domain: " WORKGROUP ",
            isGuest: false,
            requiresEncryption: true
        )
        let configuration = try server.makeConnectionConfiguration()
        #expect(configuration.host == "nas.local")
        #expect(configuration.port == 4450)
        #expect(configuration.share == "Music")
        #expect(configuration.username == "alice")
        #expect(configuration.domain == "WORKGROUP")
        #expect(!configuration.isGuest)
        #expect(configuration.requiresEncryption)
        #expect(server.effectivePassword("secret") == "secret")
    }

    @Test("guest：用户名 / 域传空，密码传空串；加密开关原样透传")
    func mapsGuestServer() throws {
        let server = SMBServer(
            displayName: "Guest",
            host: "nas.local",
            port: 445,
            share: "Public",
            username: "alice",
            domain: "WORKGROUP",
            isGuest: true,
            requiresEncryption: false
        )
        let configuration = try server.makeConnectionConfiguration()
        #expect(configuration.isGuest)
        #expect(configuration.username.isEmpty)
        #expect(configuration.domain.isEmpty)
        #expect(!configuration.requiresEncryption)
        #expect(server.effectivePassword("secret").isEmpty)
    }

    @Test("空共享映射为 nil（列表共享前可无共享）")
    func mapsEmptyShareToNil() throws {
        let server = SMBServer(displayName: "NAS", host: "nas.local", share: "", username: "alice")
        let configuration = try server.makeConnectionConfiguration()
        #expect(configuration.share == nil)
    }
}

// MARK: - ⑥ 校验

struct SMBSettingsValidatorTests {
    private func server(
        displayName: String = "NAS",
        host: String = "nas.local",
        port: Int = 445,
        share: String = "Music",
        username: String = "alice",
        isGuest: Bool = false,
        rootPath: String = ""
    ) -> SMBServer {
        SMBServer(
            displayName: displayName,
            host: host,
            port: port,
            share: share,
            username: username,
            isGuest: isGuest,
            rootPath: rootPath
        )
    }

    @Test("合法服务器通过校验；空共享在连接级校验里放行")
    func validServerPasses() {
        #expect(SMBSettingsValidator.validate(server()) == nil)
        #expect(SMBSettingsValidator.validateConnection(server(share: "")) == nil)
    }

    @Test("各校验错误分类")
    func validationErrors() {
        #expect(SMBSettingsValidator.validate(server(displayName: " ")) == .emptyDisplayName)
        #expect(SMBSettingsValidator.validate(server(host: "")) == .emptyHost)
        #expect(SMBSettingsValidator.validate(server(host: "bad host")) == .invalidHost)
        #expect(SMBSettingsValidator.validate(server(port: 0)) == .invalidPort)
        #expect(SMBSettingsValidator.validate(server(port: 70000)) == .invalidPort)
        #expect(SMBSettingsValidator.validate(server(share: "")) == .emptyShare)
        #expect(SMBSettingsValidator.validate(server(share: "bad/share")) == .invalidShare)
        #expect(SMBSettingsValidator.validate(server(username: "")) == .emptyUsername)
        #expect(SMBSettingsValidator.validate(server(rootPath: "../etc")) == .invalidRootPath)
        #expect(SMBSettingsValidator.validate(server(rootPath: "a/../b")) == .invalidRootPath)
        #expect(SMBSettingsValidator.validate(server(rootPath: "\\\\server\\share")) == .invalidRootPath)
        #expect(SMBSettingsValidator.validate(server(rootPath: "smb://nas/musics")) == .invalidRootPath)
    }

    @Test("音乐目录允许相对路径（首尾斜杠归一后通过校验）")
    func relativeRootPathPasses() {
        #expect(SMBSettingsValidator.validate(server(rootPath: "/musics/")) == nil)
        #expect(SMBSettingsValidator.validate(server(rootPath: "Parent/musics")) == nil)
    }

    @Test("guest 例外：空用户名通过校验")
    func guestSkipsUsername() {
        #expect(SMBSettingsValidator.validate(server(username: "", isGuest: true)) == nil)
        #expect(SMBSettingsValidator.validateConnection(server(host: "")) == .emptyHost)
    }
}

// MARK: - ⑦ 本地化覆盖

struct SMBLocalizationCoverageTests {
    private static let languages = ["en", "zh-Hans", "zh-Hant", "fr", "ru", "ja", "ko", "es"]
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// 从 SMBStrings.swift 源码提取全部 smb_ key（唯一来源，测试不手抄 key 清单）。
    private static func stringKeys() throws -> Set<String> {
        let url = repoRoot.appendingPathComponent("TingFi/Views/OnlineLibrary/SMBStrings.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #""(smb_[a-z0-9_]+)""#)
        let ns = source as NSString
        let keys = regex.matches(in: source, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1))
        }
        return Set(keys)
    }

    @Test("SMBStrings 的 key 在 8 个 lproj 全部存在且非空")
    func allLocalesContainSMBKeys() throws {
        var keys = try Self.stringKeys()
        #expect(keys.count >= 40, "SMBStrings key 提取失败（fail-closed）：\(keys.count)")
        keys.insert("settings_category_smb")

        var missing: [String] = []
        for language in Self.languages {
            let url = Self.repoRoot.appendingPathComponent("TingFi/Resources/\(language).lproj/Localizable.strings")
            let text = try String(contentsOf: url, encoding: .utf8)
            for key in keys.sorted() where !Self.hasNonEmptyValue(for: key, in: text) {
                missing.append("\(language):\(key)")
            }
        }
        #expect(missing.isEmpty, "缺文案：\(missing)")
    }

    private static func hasNonEmptyValue(for key: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: key)
        let pattern = "^\"\(escaped)\"\\s*=\\s*\"([^\"]*)\";"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return false
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return false
        }
        return match.range(at: 1).length > 0
    }
}
