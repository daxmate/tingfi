//
//  WebDAVWriteBackServiceTests.swift
//  TingFiTests
//
//  网络曲库 · 刮削写回编排防回归（2026-12-22）：
//  成功 / MOVE 不支持降级 / 上传失败不迁移缓存 / 改名 rekey / 冲突不覆盖。
//

import Foundation
import Testing

@testable import TingFi

/// 写通道 mock（记录调用顺序 + 可注入错误）。
actor WebDAVMockWriteChannel: WebDAVWriteChannel {
    struct Call: Equatable, Sendable {
        enum Method: String, Sendable {
            case put, move, delete
        }

        let method: Method
        let remotePath: String
        let targetPath: String?
        let overwrite: Bool?
        let contentType: String?
    }

    private(set) var calls: [Call] = []
    private var putError: WebDAVWriteError?
    private var moveError: WebDAVWriteError?
    private var deleteError: WebDAVWriteError?

    func setPutError(_ error: WebDAVWriteError?) { putError = error }
    func setMoveError(_ error: WebDAVWriteError?) { moveError = error }
    func setDeleteError(_ error: WebDAVWriteError?) { deleteError = error }
    func recordedCalls() -> [Call] { calls }

    func put(remotePath: String, fileURL: URL, contentType: String?) async throws {
        calls.append(Call(method: .put, remotePath: remotePath, targetPath: nil, overwrite: nil, contentType: contentType))
        if let putError { throw putError }
    }

    func move(from: String, to: String, overwrite: Bool) async throws {
        calls.append(Call(method: .move, remotePath: from, targetPath: to, overwrite: overwrite, contentType: nil))
        if let moveError { throw moveError }
    }

    func delete(remotePath: String) async throws {
        calls.append(Call(method: .delete, remotePath: remotePath, targetPath: nil, overwrite: nil, contentType: nil))
        if let deleteError { throw deleteError }
    }
}

struct WebDAVWriteBackServiceTests {
    private let baseURL = URL(string: "https://nas.local:5006/dav/")!

    private func makeTempRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("webdav-writeback-\(UUID().uuidString)", isDirectory: true)
    }

    private func seedCachedFile(
        cache: WebDAVCacheStore,
        remotePath: String,
        content: String,
        offlineRetained: Bool
    ) async throws -> URL {
        let (part, final) = try await cache.prepare(baseURL: baseURL, remotePath: remotePath)
        try Data(content.utf8).write(to: part)
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: remotePath)
        try await cache.commit(
            part: part,
            final: final,
            relativePath: relativePath,
            size: Int64(content.utf8.count),
            offlineRetained: offlineRetained
        )
        return final
    }

    private func makeService(
        channel: WebDAVMockWriteChannel,
        cache: WebDAVCacheStore
    ) -> WebDAVWriteBackService {
        WebDAVWriteBackService(
            channel: channel,
            cache: cache,
            baseURL: baseURL,
            makeToken: { "tok" }
        )
    }

    @Test("成功：PUT temp → MOVE(t→target, overwrite=false) → DELETE temp；不改名更新缓存索引")
    func successWithoutRenameUpdatesCache() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root, now: { Date(timeIntervalSince1970: 500) })
        let cachedURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: true
        )
        let newContent = Data("new-content".utf8)
        try newContent.write(to: cachedURL)
        let channel = WebDAVMockWriteChannel()
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: "music/a.mp3",
            localFileURL: cachedURL,
            renamedFileName: nil
        )

        #expect(result.finalRemotePath == "music/a.mp3")
        #expect(result.renamed == false)
        #expect(result.usedDirectPutFallback == false)
        let calls = await channel.recordedCalls()
        #expect(calls == [
            .init(method: .put, remotePath: "music/.a.tingfi-tmp-tok.mp3", targetPath: nil, overwrite: nil, contentType: nil),
            .init(method: .move, remotePath: "music/.a.tingfi-tmp-tok.mp3", targetPath: "music/a.mp3", overwrite: false, contentType: nil),
            .init(method: .delete, remotePath: "music/.a.tingfi-tmp-tok.mp3", targetPath: nil, overwrite: nil, contentType: nil),
        ])
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let record = await cache.record(for: relativePath)
        #expect(record?.size == Int64(newContent.count))
        #expect(record?.offlineRetained == true)
        #expect(record?.lastAccess == 500)
    }

    @Test("MOVE 不支持（405/501）→ 降级直接 PUT 目标；temp 仍被 best-effort DELETE")
    func moveNotSupportedFallsBackToDirectPut() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: false
        )
        let channel = WebDAVMockWriteChannel()
        await channel.setMoveError(.notSupported)
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: "music/a.mp3",
            localFileURL: cachedURL,
            renamedFileName: nil
        )

        #expect(result.finalRemotePath == "music/a.mp3")
        #expect(result.usedDirectPutFallback == true)
        let calls = await channel.recordedCalls()
        #expect(calls.map(\.method) == [.put, .move, .put, .delete])
        #expect(calls[2].remotePath == "music/a.mp3")
    }

    @Test("改名 + MOVE 不支持：失败不向 target 发 PUT，清理临时文件，缓存未迁移且本地归位")
    func renameWithMoveNotSupportedFailsWithoutDirectPut() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let oldURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: true
        )
        let renamedLocal = oldURL.deletingLastPathComponent().appendingPathComponent("Artist - Title.mp3")
        try Data("new".utf8).write(to: renamedLocal)
        try FileManager.default.removeItem(at: oldURL)
        let channel = WebDAVMockWriteChannel()
        await channel.setMoveError(.notSupported)
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: WebDAVWriteError.renameNotSupported) {
            _ = try await service.writeBack(
                originalRemotePath: "music/a.mp3",
                localFileURL: renamedLocal,
                renamedFileName: "Artist - Title.mp3"
            )
        }
        let calls = await channel.recordedCalls()
        let tempPath = WebDAVWriteBackPlan.temporaryPath(for: "music/Artist - Title.mp3", token: "tok")
        #expect(calls.map(\.method) == [.put, .move, .delete])
        #expect(calls.filter { $0.method == .put }.count == 1)
        #expect(calls[0].remotePath == tempPath)
        #expect(calls.contains { $0.method == .move && $0.targetPath == "music/Artist - Title.mp3" && $0.overwrite == false })
        #expect(calls.contains { $0.method == .delete && $0.remotePath == tempPath })
        #expect(!calls.contains { $0.method == .put && $0.remotePath == "music/Artist - Title.mp3" })
        #expect(FileManager.default.fileExists(atPath: oldURL.path))
        #expect(!FileManager.default.fileExists(atPath: renamedLocal.path))
        let oldRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let newRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/Artist - Title.mp3")
        #expect(await cache.record(for: oldRel)?.offlineRetained == true)
        #expect(await cache.record(for: newRel) == nil)
    }

    @Test("MOVE 冲突（412）：抛 conflict，不降级覆盖目标；临时文件清理；缓存不迁移")
    func moveConflictFailsWithoutOverwriting() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let oldURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: true
        )
        let renamedLocal = oldURL.deletingLastPathComponent().appendingPathComponent("Artist - Title.mp3")
        try Data("new".utf8).write(to: renamedLocal)
        try FileManager.default.removeItem(at: oldURL)
        let channel = WebDAVMockWriteChannel()
        await channel.setMoveError(.conflict)
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: WebDAVWriteError.conflict) {
            _ = try await service.writeBack(
                originalRemotePath: "music/a.mp3",
                localFileURL: renamedLocal,
                renamedFileName: "Artist - Title.mp3"
            )
        }
        let calls = await channel.recordedCalls()
        #expect(calls.map(\.method) == [.put, .move, .delete])
        // 失败后本地文件归位原缓存 key；原 record 保留，新 key 未写入
        #expect(FileManager.default.fileExists(atPath: oldURL.path))
        let oldRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let newRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/Artist - Title.mp3")
        #expect(await cache.record(for: oldRel)?.offlineRetained == true)
        #expect(await cache.record(for: newRel) == nil)
    }

    @Test("上传失败（PUT temp）：抛分类错误，缓存保持原 key、不迁移，本地文件归位")
    func putFailureDoesNotMigrateCache() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let oldURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: true
        )
        let renamedLocal = oldURL.deletingLastPathComponent().appendingPathComponent("Artist - Title.mp3")
        try Data("new".utf8).write(to: renamedLocal)
        try FileManager.default.removeItem(at: oldURL)
        let channel = WebDAVMockWriteChannel()
        await channel.setPutError(.serverError(500))
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: WebDAVWriteError.serverError(500)) {
            _ = try await service.writeBack(
                originalRemotePath: "music/a.mp3",
                localFileURL: renamedLocal,
                renamedFileName: "Artist - Title.mp3"
            )
        }
        let calls = await channel.recordedCalls()
        #expect(calls.map(\.method) == [.put])
        #expect(FileManager.default.fileExists(atPath: oldURL.path))
        #expect(!FileManager.default.fileExists(atPath: renamedLocal.path))
        let oldRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let newRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/Artist - Title.mp3")
        #expect(await cache.record(for: oldRel) != nil)
        #expect(await cache.record(for: newRel) == nil)
    }

    @Test("改名成功：缓存 rekey 到最终 remotePath，保留 offlineRetained，旧 key 删除")
    func renameMigratesCacheKey() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root, now: { Date(timeIntervalSince1970: 900) })
        let oldURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: true
        )
        let renamedLocal = oldURL.deletingLastPathComponent().appendingPathComponent("Artist - Title.mp3")
        let newContent = Data("new-tagged-content".utf8)
        try newContent.write(to: renamedLocal)
        try FileManager.default.removeItem(at: oldURL)
        let channel = WebDAVMockWriteChannel()
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: "music/a.mp3",
            localFileURL: renamedLocal,
            renamedFileName: "Artist - Title.mp3"
        )

        #expect(result.finalRemotePath == "music/Artist - Title.mp3")
        #expect(result.renamed == true)
        let oldRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let newRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/Artist - Title.mp3")
        #expect(await cache.record(for: oldRel) == nil)
        let newRecord = await cache.record(for: newRel)
        #expect(newRecord?.size == Int64(newContent.count))
        #expect(newRecord?.offlineRetained == true)
        #expect(newRecord?.lastAccess == 900)
        let newCachedURL = await cache.cachedURL(baseURL: baseURL, remotePath: "music/Artist - Title.mp3")
        #expect(newCachedURL != nil)
        #expect(await cache.cachedURL(baseURL: baseURL, remotePath: "music/a.mp3") == nil)
        #expect(!FileManager.default.fileExists(atPath: renamedLocal.path))
    }

    @Test("改名成功但新 key 已被并发缓存占用：不覆盖新缓存，旧 key 清理")
    func renameDoesNotOverwriteConcurrentNewCache() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root, now: { Date(timeIntervalSince1970: 700) })
        let oldURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: true
        )
        let newCachedURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/Artist - Title.mp3",
            content: "concurrent-cache",
            offlineRetained: false
        )
        let renamedLocal = oldURL.deletingLastPathComponent().appendingPathComponent("Artist - Title.mp3")
        try Data("new-tagged".utf8).write(to: renamedLocal)
        try FileManager.default.removeItem(at: oldURL)
        let channel = WebDAVMockWriteChannel()
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: "music/a.mp3",
            localFileURL: renamedLocal,
            renamedFileName: "Artist - Title.mp3"
        )

        #expect(result.finalRemotePath == "music/Artist - Title.mp3")
        let oldRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let newRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/Artist - Title.mp3")
        #expect(await cache.record(for: oldRel) == nil)
        let newRecord = await cache.record(for: newRel)
        #expect(newRecord?.size == Int64("concurrent-cache".utf8.count))
        #expect(newRecord?.offlineRetained == false)
        #expect(try String(contentsOf: newCachedURL, encoding: .utf8) == "concurrent-cache")
        #expect(!FileManager.default.fileExists(atPath: renamedLocal.path))
    }

    @Test("临时文件清理失败不掩盖主结果")
    func deleteFailureDoesNotMaskSuccess() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(
            cache: cache,
            remotePath: "music/a.mp3",
            content: "old",
            offlineRetained: false
        )
        let channel = WebDAVMockWriteChannel()
        await channel.setDeleteError(.network)
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: "music/a.mp3",
            localFileURL: cachedURL,
            renamedFileName: nil
        )
        #expect(result.finalRemotePath == "music/a.mp3")
    }
}
