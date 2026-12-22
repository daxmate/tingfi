//
//  SMBAddressTests.swift
//  TingFiMacTests
//
//  网络曲库 SMB 批次 M0 · 地址 / 共享名 / 配置纯逻辑防回归（2026-12-22）。
//
//  TingFiMacTests 直接编译 SMBConfiguration.swift（不链接 App target、不链接 AMSMB2）⇒
//  无 @testable import。覆盖：
//  ① smb:// URL 与裸 host 解析：默认端口、share/path、userinfo（domain;user:password）
//  ② 百分号路径只解码一次 / 反斜杠分隔 / 首尾斜杠 / .. 拒绝
//  ③ 拒绝项：空 host、非法端口、非 smb scheme、非法共享名、控制字符
//  ④ 共享名校验（空 / .. / 非法字符 / 80 字节上限）
//  ⑤ 连接配置：拆分表单字段、guest / encryption 开关、缺共享
//  ⑥ SMBError 映射：NTSTATUS 文案、POSIX errno、取消、地址错误
//  ⑦ 列表排序：目录优先 + 本地化名称排序
//

import Foundation
import Testing

struct SMBAddressParsingTests {
    @Test("完整 URL：host/port/share/path")
    func parsesFullURL() throws {
        let address = try SMBAddress.parse("smb://192.168.1.10:4450/Music/Library/Artist/")
        #expect(address.host == "192.168.1.10")
        #expect(address.port == 4450)
        #expect(address.share == "Music")
        #expect(address.path == "Library/Artist")
        #expect(address.username == nil)
        #expect(address.domain == nil)
        #expect(address.password == nil)
    }

    @Test("默认端口 445，缺省 share/path 为 nil / 空串")
    func defaultsToPort445() throws {
        let address = try SMBAddress.parse("smb://nas.local")
        #expect(address.host == "nas.local")
        #expect(address.port == 445)
        #expect(address.share == nil)
        #expect(address.path.isEmpty)
    }

    @Test("裸 host（不带 scheme）")
    func parsesBareHost() throws {
        let hostOnly = try SMBAddress.parse("  NAS.Local  ")
        #expect(hostOnly.host == "nas.local")
        #expect(hostOnly.port == 445)
        #expect(hostOnly.share == nil)

        let withShare = try SMBAddress.parse("nas.local:1445/Music/a/b.mp3")
        #expect(withShare.host == "nas.local")
        #expect(withShare.port == 1445)
        #expect(withShare.share == "Music")
        #expect(withShare.path == "a/b.mp3")
    }

    @Test("userinfo：domain;user:password")
    func parsesDomainUserPassword() throws {
        let address = try SMBAddress.parse("smb://workgroup;alice:secret@nas.local/Music")
        #expect(address.host == "nas.local")
        #expect(address.username == "alice")
        #expect(address.domain == "workgroup")
        #expect(address.password == "secret")
        #expect(address.share == "Music")
    }

    @Test("userinfo：domain\\user 与裸 user")
    func parsesWindowsAndBareUser() throws {
        let windows = try SMBAddress.parse("smb://CORP\\bob@nas.local/Music")
        #expect(windows.username == "bob")
        #expect(windows.domain == "CORP")
        #expect(windows.password == nil)

        let bare = try SMBAddress.parse("smb://bob@nas.local/Music")
        #expect(bare.username == "bob")
        #expect(bare.domain == nil)
    }

    @Test("userinfo 百分号解码 + 空用户名视为 nil")
    func decodesUserInfo() throws {
        let address = try SMBAddress.parse("smb://dom;alice%20smith:p%40ss@nas.local/Music")
        #expect(address.username == "alice smith")
        #expect(address.password == "p@ss")

        let empty = try SMBAddress.parse("smb://@nas.local/Music")
        #expect(empty.username == nil)
        #expect(empty.host == "nas.local")
    }

    @Test("IPv6：带方括号 + 端口；裸 IPv6 无端口")
    func parsesIPv6() throws {
        let bracketed = try SMBAddress.parse("smb://[fe80::1]:4450/Music")
        #expect(bracketed.host == "fe80::1")
        #expect(bracketed.port == 4450)
        #expect(bracketed.share == "Music")

        let bare = try SMBAddress.parse("fe80::1")
        #expect(bare.host == "fe80::1")
        #expect(bare.port == 445)
    }

    @Test("路径：百分号只解码一次、反斜杠当分隔、丢空段与 .")
    func normalizesPaths() throws {
        let encoded = try SMBAddress.parse("smb://nas/Music/My%20Music/%E5%91%A8/")
        #expect(encoded.share == "Music")
        #expect(encoded.path == "My Music/周")

        let literal = try SMBAddress.parse("smb://nas/Music/a%2520b")
        #expect(literal.path == "a%20b")

        let backslashes = try SMBAddress.parse("smb://nas/Music//a\\.\\b/")
        #expect(backslashes.share == "Music")
        #expect(backslashes.path == "a/b")

        let rootSlash = try SMBAddress.parse("smb://nas/")
        #expect(rootSlash.share == nil)
        #expect(rootSlash.path.isEmpty)
    }

    @Test("路径穿越 .. 被拒绝")
    func rejectsPathTraversal() {
        #expect(throws: SMBAddressError.invalidPath("Music/a/../b")) {
            try SMBAddress.parse("smb://nas/Music/a/../b")
        }
        #expect(throws: SMBAddressError.invalidPath("../x")) {
            try SMBAddress.normalizedRelativePath("../x")
        }
    }

    @Test("拒绝：空地址 / 空 host")
    func rejectsEmptyHost() {
        #expect(throws: SMBAddressError.emptyHost) { try SMBAddress.parse("") }
        #expect(throws: SMBAddressError.emptyHost) { try SMBAddress.parse("   ") }
        #expect(throws: SMBAddressError.emptyHost) { try SMBAddress.parse("smb://") }
        #expect(throws: SMBAddressError.emptyHost) { try SMBAddress.parse("smb:///Music") }
        #expect(throws: SMBAddressError.emptyHost) { try SMBAddress.parse("smb://:445/Music") }
        #expect(throws: SMBAddressError.emptyHost) { try SMBAddress(host: " ") }
    }

    @Test("拒绝：非 smb scheme")
    func rejectsOtherSchemes() {
        #expect(throws: SMBAddressError.unsupportedScheme("http")) {
            try SMBAddress.parse("http://nas.local/Music")
        }
        #expect(throws: SMBAddressError.unsupportedScheme("cifs")) {
            try SMBAddress.parse("CIFS://nas.local/Music")
        }
    }

    @Test("拒绝：非法端口")
    func rejectsInvalidPorts() {
        #expect(throws: SMBAddressError.invalidPort("0")) { try SMBAddress.parse("smb://nas:0/Music") }
        #expect(throws: SMBAddressError.invalidPort("65536")) { try SMBAddress.parse("smb://nas:65536/Music") }
        #expect(throws: SMBAddressError.invalidPort("abc")) { try SMBAddress.parse("smb://nas:abc/Music") }
        #expect(throws: SMBAddressError.invalidPort("")) { try SMBAddress.parse("smb://nas:/Music") }
        #expect(throws: SMBAddressError.invalidPort("+445")) { try SMBAddress.parse("smb://nas:+445/Music") }
    }

    @Test("拒绝：非法 host 字符")
    func rejectsInvalidHosts() {
        #expect(throws: SMBAddressError.invalidHost("nas local")) {
            try SMBAddress.parse("smb://nas local/Music")
        }
        #expect(throws: SMBAddressError.invalidHost("nas\tx")) {
            try SMBAddress.parse("smb://nas\tx/Music")
        }
    }

    @Test("拒绝：非法共享名（解析路径首段）")
    func rejectsInvalidShareInURL() {
        #expect(throws: SMBAddressError.invalidShareName("bad:name")) {
            try SMBAddress.parse("smb://nas/bad:name")
        }
        #expect(throws: SMBAddressError.invalidPath("../x")) {
            try SMBAddress.parse("smb://nas/../x")
        }
    }

    @Test("query / fragment 被剥掉")
    func stripsQueryAndFragment() throws {
        let address = try SMBAddress.parse("smb://nas/Music/a.mp3?x=1#frag")
        #expect(address.share == "Music")
        #expect(address.path == "a.mp3")
    }
}

struct SMBShareNameTests {
    @Test("合法共享名")
    func acceptsValidNames() throws {
        #expect(SMBShareName.isValid("Music"))
        #expect(SMBShareName.isValid("My Share"))
        #expect(SMBShareName.isValid("音乐"))
        #expect(try SMBShareName.normalized("  Music  ") == "Music")
    }

    @Test("非法共享名")
    func rejectsInvalidNames() {
        #expect(!SMBShareName.isValid(""))
        #expect(!SMBShareName.isValid("   "))
        #expect(!SMBShareName.isValid("."))
        #expect(!SMBShareName.isValid(".."))
        #expect(!SMBShareName.isValid("a/b"))
        #expect(!SMBShareName.isValid("a\\b"))
        #expect(!SMBShareName.isValid("a:b"))
        #expect(!SMBShareName.isValid("a*b"))
        #expect(!SMBShareName.isValid("a?b"))
        #expect(!SMBShareName.isValid("a\"b"))
        #expect(!SMBShareName.isValid("a<b"))
        #expect(!SMBShareName.isValid("a>b"))
        #expect(!SMBShareName.isValid("a|b"))
        #expect(!SMBShareName.isValid("a\nb"))
        #expect(!SMBShareName.isValid(String(repeating: "a", count: 81)))
        // 80 字节上限：27 个汉字 = 81 字节 → 拒绝；26 个 = 78 字节 → 通过
        #expect(!SMBShareName.isValid(String(repeating: "音", count: 27)))
        #expect(SMBShareName.isValid(String(repeating: "音", count: 26)))
    }
}

struct SMBConnectionConfigurationTests {
    @Test("拆分表单字段：host/port/share/username/domain/guest/encryption/timeout")
    func buildsFromSplitFields() throws {
        let config = try SMBConnectionConfiguration(
            host: " NAS.Local ",
            port: 4450,
            share: " Music ",
            username: " alice ",
            domain: " WORKGROUP ",
            isGuest: true,
            requiresEncryption: true,
            timeout: 12
        )
        #expect(config.host == "nas.local")
        #expect(config.port == 4450)
        #expect(config.share == "Music")
        #expect(config.username == "alice")
        #expect(config.domain == "WORKGROUP")
        #expect(config.isGuest)
        #expect(config.requiresEncryption)
        #expect(config.timeout == 12)
    }

    @Test("share 为空串 → nil（先列共享再选）；默认值 445 / 30s / 非 guest")
    func normalizesEmptyShare() throws {
        let config = try SMBConnectionConfiguration(host: "nas.local", share: "  ")
        #expect(config.share == nil)
        #expect(config.port == 445)
        #expect(config.timeout == 30)
        #expect(!config.isGuest)
        #expect(!config.requiresEncryption)
        #expect(config.username.isEmpty)
        #expect(config.domain.isEmpty)
    }

    @Test("从解析出的 SMBAddress 构造（不带密码）")
    func buildsFromAddress() throws {
        let address = try SMBAddress.parse("smb://dom;alice:pw@nas.local:1445/Music/a")
        let config = try SMBConnectionConfiguration(address: address, requiresEncryption: true)
        #expect(config.host == "nas.local")
        #expect(config.port == 1445)
        #expect(config.share == "Music")
        #expect(config.username == "alice")
        #expect(config.domain == "dom")
        #expect(config.requiresEncryption)
    }

    @Test("拒绝：非法端口 / 非法共享名 / 空 host")
    func rejectsInvalidFields() {
        #expect(throws: SMBAddressError.invalidPort("70000")) {
            try SMBConnectionConfiguration(host: "nas.local", port: 70000, share: "Music")
        }
        #expect(throws: SMBAddressError.invalidShareName("..")) {
            try SMBConnectionConfiguration(host: "nas.local", share: "..")
        }
        #expect(throws: SMBAddressError.emptyHost) {
            try SMBConnectionConfiguration(host: "", share: "Music")
        }
    }
}

struct SMBErrorMappingTests {
    @Test("CancellationError → cancelled")
    func mapsCancellation() {
        #expect(SMBError.map(CancellationError()) == .cancelled)
        #expect(SMBError.map(SMBError.accessDenied) == .accessDenied)
    }

    @Test("NTSTATUS 文案：登录失败 / 无此共享 / 路径不存在 / 超时 / 取消 / 不支持 / 会话断开")
    func mapsNTStatus() {
        #expect(SMBError.map(posix(.EACCES, "Error 0xC000006D: STATUS_LOGON_FAILURE")) == .authenticationFailed)
        #expect(SMBError.map(posix(.EACCES, "Error 0xC000006A: STATUS_WRONG_PASSWORD")) == .authenticationFailed)
        #expect(SMBError.map(posix(.EACCES, "Error 0xC0000022: STATUS_ACCESS_DENIED")) == .accessDenied)
        #expect(SMBError.map(posix(.ENOENT, "Error 0xC00000CC: STATUS_BAD_NETWORK_NAME")) == .shareNotFound)
        #expect(SMBError.map(posix(.ENOENT, "Error 0xC0000034: STATUS_OBJECT_NAME_NOT_FOUND")) == .notFound)
        #expect(SMBError.map(posix(.ETIMEDOUT, "Error 0xC00000B5: STATUS_IO_TIMEOUT")) == .timeout)
        #expect(SMBError.map(posix(.ECANCELED, "Error 0xC0000120: STATUS_CANCELLED")) == .cancelled)
        #expect(SMBError.map(posix(.EINVAL, "Error 0xC00000BB: STATUS_NOT_SUPPORTED")) == .notSupported)
        #expect(SMBError.map(posix(.ENETRESET, "Error 0xC0000203: STATUS_USER_SESSION_DELETED")) == .connectionFailed)
    }

    @Test("POSIX errno：连接被拒 / 权限 / 不存在 / 超时 / 不支持 / 其它 IO")
    func mapsPOSIXCodes() {
        #expect(SMBError.map(POSIXError(.ECONNREFUSED)) == .connectionFailed)
        #expect(SMBError.map(POSIXError(.EACCES)) == .accessDenied)
        #expect(SMBError.map(POSIXError(.ENOENT)) == .notFound)
        #expect(SMBError.map(POSIXError(.ETIMEDOUT)) == .timeout)
        #expect(SMBError.map(POSIXError(.ECANCELED)) == .cancelled)
        #expect(SMBError.map(POSIXError(.ENOTCONN)) == .connectionFailed)
        #expect(SMBError.map(POSIXError(.EOPNOTSUPP)) == .notSupported)
        #expect(SMBError.map(POSIXError(.EIO)) == .ioFailure(EIO))
    }

    @Test("地址错误映射：路径非法 → invalidArgument；其余 → invalidAddress")
    func mapsAddressErrors() {
        #expect(SMBError.map(SMBAddressError.invalidPath("..")) == .invalidArgument)
        #expect(SMBError.map(SMBAddressError.emptyHost) == .invalidAddress)
        #expect(SMBError.map(SMBAddressError.invalidPort("0")) == .invalidAddress)
    }

    private func posix(_ code: POSIXErrorCode, _ message: String) -> POSIXError {
        POSIXError(code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

struct SMBEntrySortingTests {
    @Test("目录优先，其次按名称本地化排序，同名按 name 稳定")
    func sortsDirectoriesFirst() {
        let entries = [
            SMBEntry(name: "b.mp3", isDirectory: false, size: 1, modifiedDate: nil),
            SMBEntry(name: "B", isDirectory: true, size: nil, modifiedDate: nil),
            SMBEntry(name: "a.mp3", isDirectory: false, size: 2, modifiedDate: nil),
            SMBEntry(name: "A", isDirectory: true, size: nil, modifiedDate: nil),
        ]
        let sorted = SMBEntry.displaySorted(entries)
        #expect(sorted.map(\.name) == ["A", "B", "a.mp3", "b.mp3"])
        #expect(sorted.filter(\.isDirectory).count == 2)
    }
}
