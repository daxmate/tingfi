//
//  LibraryIndexerSharedImportTests.swift
//  TingFiTests
//
//  共享容器「遗留文件搬家」：LibraryIndexer.processLegacySharedFiles(from:fileManager:)。
//
//  为什么需要：这条路径把 App Group 共享容器 Documents/Music 里的音频拷进曲库并删原件，
//  是「用户从分享面板导入的歌会不会丢」的唯一防线；此前 153 行 0 覆盖，且内部硬编码
//  FileManager.default + Documents 根解析，无法在测试里脱离真机容器运行。
//  本批加 `fileManager:` 注入缝（生产默认 .default，行为不变）后，用临时目录 +
//  DocumentsRootFileManager 覆盖：空目录 / 正常搬家 / 非音频忽略 / 重名保留 /
//  拷贝失败保留原件 / 幂等重跑。
//
// target: ios-only
//
import Foundation
import Testing

@testable import TingFi

@Suite("共享容器遗留文件导入：processLegacySharedFiles", .serialized)
struct LibraryIndexerSharedImportTests {
    // MARK: - Fixture

    private struct Fixture {
        let base: URL
        let documentsRoot: URL
        let shared: URL

        var localMusic: URL {
            documentsRoot.appendingPathComponent(LibraryRoot.musicDirectoryName, isDirectory: true)
        }

        var sharedMusic: URL {
            shared.appendingPathComponent("Documents").appendingPathComponent(LibraryRoot.musicDirectoryName)
        }
    }

    private func makeFixture() throws -> Fixture {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-shared-import-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("Documents", isDirectory: true)
        let shared = base.appendingPathComponent("SharedContainer", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        return Fixture(base: base, documentsRoot: root, shared: shared)
    }

    @discardableResult
    private func seedSharedFile(_ name: String, contents: String, in fixture: Fixture) throws -> URL {
        try FileManager.default.createDirectory(at: fixture.sharedMusic, withIntermediateDirectories: true)
        let url = fixture.sharedMusic.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    /// 注入 FM 在调用点就地构造（Swift 6 region isolation：新建的 non-Sendable 值
    /// 作为「传出的独立区域」才允许送进 nonisolated async 生产函数；若先存进 fixture
    /// 再传，fixture 其它字段的后续使用会让编译器判为数据竞争风险）。
    private func runImport(_ fixture: Fixture) async {
        await LibraryIndexer().processLegacySharedFiles(
            from: fixture.shared,
            fileManager: DocumentsRootFileManager(documentsRoot: fixture.documentsRoot)
        )
    }

    // MARK: - 1. 空共享容器

    @Test("共享容器没有 Documents/Music：创建本地 Music 目录并直接返回")
    func emptySharedContainerCreatesLocalMusicOnly() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }

        await runImport(fixture)

        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: fixture.localMusic.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.localMusic.path).isEmpty)
    }

    // MARK: - 2. 正常搬家

    @Test("音频文件：拷进曲库并从共享容器删除原件")
    func audioFileIsCopiedAndRemovedFromShared() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let sharedFile = try seedSharedFile("song.mp3", contents: "audio-bytes", in: fixture)

        await runImport(fixture)

        let localFile = fixture.localMusic.appendingPathComponent("song.mp3")
        #expect(try String(contentsOf: localFile, encoding: .utf8) == "audio-bytes")
        #expect(!FileManager.default.fileExists(atPath: sharedFile.path), "拷成功后必须删共享容器里的原件")
    }

    // MARK: - 3. 非音频忽略

    @Test("非音频扩展名：搬进曲库之外的容器文件保持不动")
    func nonAudioFilesAreLeftUntouched() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let textFile = try seedSharedFile("notes.txt", contents: "not audio", in: fixture)

        await runImport(fixture)

        #expect(FileManager.default.fileExists(atPath: textFile.path))
        #expect(!FileManager.default.fileExists(
            atPath: fixture.localMusic.appendingPathComponent("notes.txt").path
        ))
    }

    // MARK: - 4. 重名

    @Test("曲库已有同名文件：保留本地版本，不覆盖、不删共享原件")
    func existingLocalFileWins() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        try FileManager.default.createDirectory(at: fixture.localMusic, withIntermediateDirectories: true)
        let localFile = fixture.localMusic.appendingPathComponent("song.flac")
        try Data("local-version".utf8).write(to: localFile)
        let sharedFile = try seedSharedFile("song.flac", contents: "shared-version", in: fixture)

        await runImport(fixture)

        #expect(try String(contentsOf: localFile, encoding: .utf8) == "local-version")
        #expect(FileManager.default.fileExists(atPath: sharedFile.path), "跳过时必须留着共享原件，等人工处理")
    }

    // MARK: - 5. 拷贝失败

    @Test("拷贝失败：保留共享原件，本地不留半成品")
    func copyFailureKeepsOriginal() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let sharedFile = try seedSharedFile("broken.mp3", contents: "audio-bytes", in: fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sharedFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sharedFile.path) }

        await runImport(fixture)

        #expect(FileManager.default.fileExists(atPath: sharedFile.path), "拷失败绝不能删原件（否则用户丢歌）")
        #expect(!FileManager.default.fileExists(
            atPath: fixture.localMusic.appendingPathComponent("broken.mp3").path
        ))
    }

    // MARK: - 6. 幂等重跑

    @Test("幂等：重跑一轮不重复拷贝、不覆盖已入库文件")
    func secondRunIsNoOp() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        try seedSharedFile("a.mp3", contents: "a", in: fixture)
        try seedSharedFile("b.wav", contents: "b", in: fixture)

        await runImport(fixture)
        await runImport(fixture)

        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.localMusic.path).sorted()
        #expect(names == ["a.mp3", "b.wav"])
        #expect(try String(contentsOf: fixture.localMusic.appendingPathComponent("a.mp3"), encoding: .utf8) == "a")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.sharedMusic.path).isEmpty)
    }
}
