//  MacImportNamingTests.swift
//  TingFiTests
//
//  文件拖入导入的目标命名纯逻辑防回归测试（web 版 useDragImport 对齐：
//  复制进曲库、同名加后缀、只收音频）。改坏命名/过滤规则会在 CI 暴露。

import Foundation
import Testing

@testable import TingFi
struct MacImportNamingTests {
    // MARK: - isImportable（只收引擎支持格式）

    @Test("支持格式可导入")
    func supportedFormatsImportable() {
        for ext in LibraryAudioFormats.allSupported {
            let url = URL(fileURLWithPath: "/tmp/song.\(ext)")
            #expect(MacImportNaming.isImportable(url: url), "\(ext) 应可导入")
        }
    }

    @Test("非音频/未知扩展名不可导入")
    func nonAudioRejected() {
        #expect(!MacImportNaming.isImportable(url: URL(fileURLWithPath: "/tmp/song.mp4")))
        #expect(!MacImportNaming.isImportable(url: URL(fileURLWithPath: "/tmp/song.txt")))
        #expect(!MacImportNaming.isImportable(url: URL(fileURLWithPath: "/tmp/noext")))
        #expect(!MacImportNaming.isImportable(url: URL(fileURLWithPath: "/tmp/song.wma")))
    }

    @Test("扩展名大小写不敏感")
    func extensionCaseInsensitive() {
        #expect(MacImportNaming.isImportable(url: URL(fileURLWithPath: "/tmp/song.FLAC")))
        #expect(MacImportNaming.isImportable(url: URL(fileURLWithPath: "/tmp/song.Mp3")))
    }

    // MARK: - uniqueDestinationURL（同名加后缀）

    @Test("目标不存在 → 直接用原名")
    func noConflictUsesOriginalName() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qqplayer-import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dest = MacImportNaming.uniqueDestinationURL(in: dir, sourceName: "song.flac")
        #expect(dest.lastPathComponent == "song.flac")
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    @Test("已存在同名 → 加 ' 2' 后缀")
    func conflictGetsSuffix() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qqplayer-import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = dir.appendingPathComponent("song.flac")
        try Data("existing".utf8).write(to: existing)

        let dest = MacImportNaming.uniqueDestinationURL(in: dir, sourceName: "song.flac")
        #expect(dest.lastPathComponent == "song 2.flac")
    }

    @Test("同名连续占用 → 递增后缀直到可用")
    func repeatedConflictIncrements() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qqplayer-import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["song.flac", "song 2.flac", "song 3.flac"] {
            try Data(name.utf8).write(to: dir.appendingPathComponent(name))
        }

        let dest = MacImportNaming.uniqueDestinationURL(in: dir, sourceName: "song.flac")
        #expect(dest.lastPathComponent == "song 4.flac")
    }

    @Test("无扩展名文件冲突也加后缀")
    func extensionlessConflict() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qqplayer-import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("x".utf8).write(to: dir.appendingPathComponent("song"))
        let dest = MacImportNaming.uniqueDestinationURL(in: dir, sourceName: "song")
        #expect(dest.lastPathComponent == "song 2")
    }

    // MARK: - MacDropURLResolver（Finder file:// 载荷解析）

    @Test("file URL 字符串解析为本地 URL（含 %20）")
    func resolveFileURLStringDecodesPercentEncoding() throws {
        let url = try #require(MacDropURLResolver.resolve(string: "file:///Users/me/Music/a%20b.opus"))
        #expect(url.isFileURL)
        #expect(url.path == "/Users/me/Music/a b.opus")
        #expect(url.pathExtension == "opus")
    }

    @Test("裸绝对路径原样解析")
    func resolveBareAbsolutePath() throws {
        let url = try #require(MacDropURLResolver.resolve(string: "/Users/me/Music/song.ogg"))
        #expect(url.isFileURL)
        #expect(url.path == "/Users/me/Music/song.ogg")
    }

    @Test("裸路径里的 %20 先解码")
    func resolveBarePathPercentDecoded() throws {
        let url = try #require(MacDropURLResolver.resolve(string: "/Users/me/My%20Music/song.opus"))
        #expect(url.path == "/Users/me/My Music/song.opus")
    }

    @Test("空串 / 纯空白 → nil")
    func resolveEmptyStringIsNil() {
        #expect(MacDropURLResolver.resolve(string: "") == nil)
        #expect(MacDropURLResolver.resolve(string: "   \n") == nil)
    }

    @Test("非文件 scheme → nil")
    func resolveHTTPIsNil() {
        #expect(MacDropURLResolver.resolve(string: "http://example.com/a.mp3") == nil)
        #expect(MacDropURLResolver.resolve(string: "https://example.com/a%20b.mp3") == nil)
    }

    @Test("畸形 scheme 串 → nil")
    func resolveMalformedSchemeIsNil() {
        #expect(MacDropURLResolver.resolve(string: "://no-scheme/a.mp3") == nil)
    }

    @Test("未转义空格的 file URL 走兜底解析")
    func resolveUnescapedSpaceFileURL() throws {
        let url = try #require(MacDropURLResolver.resolve(string: "file:///Users/me/My Music/a b.opus"))
        #expect(url.path == "/Users/me/My Music/a b.opus")
    }

    @Test("item：URL 原样返回，非文件 URL → nil")
    func resolveItemURL() throws {
        let fileURL = URL(fileURLWithPath: "/Users/me/a.mp3")
        #expect(MacDropURLResolver.resolve(item: fileURL) == fileURL)
        let remote = try #require(URL(string: "http://example.com/a.mp3"))
        #expect(MacDropURLResolver.resolve(item: remote) == nil)
    }

    @Test("item：UTF-8 Data 的 file:// 字符串正确解析（回归：不再拼垃圾路径）")
    func resolveItemData() throws {
        let data = Data("file:///tmp/a%20b.mp3".utf8)
        let url = try #require(MacDropURLResolver.resolve(item: data))
        #expect(url.path == "/tmp/a b.mp3")
        #expect(!url.path.contains("file:"))
    }

    @Test("item：非 UTF-8 Data → nil")
    func resolveItemInvalidData() {
        #expect(MacDropURLResolver.resolve(item: Data([0xFF, 0xFE, 0x00, 0x01])) == nil)
    }

    @Test("item：String 可解析，不支持类型 → nil")
    func resolveItemStringAndUnsupported() {
        #expect(MacDropURLResolver.resolve(item: "/tmp/a.flac")?.path == "/tmp/a.flac")
        #expect(MacDropURLResolver.resolve(item: 42) == nil)
        #expect(MacDropURLResolver.resolve(item: NSNull()) == nil)
    }

    // MARK: - rejectionReason（导入拒绝原因）

    @Test("可导入格式无拒绝原因（扩展名大小写不敏感）")
    func rejectionNilForSupported() {
        #expect(MacImportNaming.rejectionReason(for: URL(fileURLWithPath: "/tmp/a.mp3")) == nil)
        #expect(MacImportNaming.rejectionReason(for: URL(fileURLWithPath: "/tmp/a.OPUS")) == nil)
    }

    @Test("不支持扩展名 → unsupportedFormat")
    func rejectionUnsupportedFormat() {
        #expect(MacImportNaming.rejectionReason(for: URL(fileURLWithPath: "/tmp/a.txt")) == .unsupportedFormat)
    }

    @Test("非文件 URL → notFileURL")
    func rejectionNotFileURL() throws {
        let url = try #require(URL(string: "http://example.com/a.mp3"))
        #expect(MacImportNaming.rejectionReason(for: url) == .notFileURL)
    }
}
