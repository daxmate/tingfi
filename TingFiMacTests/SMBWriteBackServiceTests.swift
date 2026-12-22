//
//  SMBWriteBackServiceTests.swift
//  TingFiMacTests
//
//  网络曲库 · SMB 写回编排防回归（2026-12-22）：
//  成功不改名 / 成功改名 / 上传失败 / 冲突降级覆盖 / 改名冲突 / 改名不支持 MOVE / 取消 / 缓存恢复。
//  TingFiMacTests 直接编译纯逻辑与编排源（无 @testable import）。
//

import Foundation
import Testing

enum MockSMBWriteError: Error, Sendable, Equatable {
    case smb(SMBError)
    case cancelled
}

actor MockSMBWriteChannel: SMBWriteChannel {
    struct Call: Equatable, Sendable {
        enum Method: String, Sendable {
            case upload, overwrite, move, delete
        }

        let method: Method
        let remotePath: String
        let targetPath: String?
    }

    private(set) var calls: [Call] = []
    private var uploadError: MockSMBWriteError?
    private var overwriteError: MockSMBWriteError?
    private var moveError: MockSMBWriteError?
    private var deleteError: MockSMBWriteError?

    func setUploadError(_ error: MockSMBWriteError?) { uploadError = error }
    func setOverwriteError(_ error: MockSMBWriteError?) { overwriteError = error }
    func setMoveError(_ error: MockSMBWriteError?) { moveError = error }
    func setDeleteError(_ error: MockSMBWriteError?) { deleteError = error }
    func recordedCalls() -> [Call] { calls }

    private func throwIfNeeded(_ error: MockSMBWriteError?) throws {
        guard let error else { return }
        switch error {
        case .smb(let smbError): throw smbError
        case .cancelled: throw CancellationError()
        }
    }

    func upload(remotePath: String, fileURL: URL) async throws {
        calls.append(Call(method: .upload, remotePath: remotePath, targetPath: nil))
        try throwIfNeeded(uploadError)
    }

    func overwrite(remotePath: String, fileURL: URL) async throws {
        calls.append(Call(method: .overwrite, remotePath: remotePath, targetPath: nil))
        try throwIfNeeded(overwriteError)
    }

    func move(from: String, to: String) async throws {
        calls.append(Call(method: .move, remotePath: from, targetPath: to))
        try throwIfNeeded(moveError)
    }

    func delete(remotePath: String) async throws {
        calls.append(Call(method: .delete, remotePath: remotePath, targetPath: nil))
        try throwIfNeeded(deleteError)
    }
}

struct SMBWriteBackServiceTests {
    private let baseURL = URL(string: "smb://nas.local:445")!
    private let share = "Public"
    private let originalRemote = "Public/musics/a.mp3"
    private let tempChannelPath = "musics/.a.tingfi-tmp-tok.mp3"
    private let targetChannelPath = "musics/a.mp3"

    private func makeTempRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("smb-writeback-\(UUID().uuidString)", isDirectory: true)
    }

    private func seedCachedFile(
        cache: WebDAVCacheStore,
        remotePath: String,
        content: String,
        offlineRetained: Bool = false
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
        channel: MockSMBWriteChannel,
        cache: WebDAVCacheStore
    ) -> SMBWriteBackService {
        SMBWriteBackService(
            channel: channel,
            cache: cache,
            baseURL: baseURL,
            share: share,
            makeToken: { "tok" }
        )
    }

    @Test("成功不改名：upload temp → move → delete temp；缓存原地更新 size/lastAccess")
    func successWithoutRenameUpdatesCache() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root, now: { Date(timeIntervalSince1970: 700) })
        let cachedURL = try await seedCachedFile(
            cache: cache,
            remotePath: originalRemote,
            content: "old",
            offlineRetained: true
        )
        let newContent = Data("new-content".utf8)
        try newContent.write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: originalRemote,
            localFileURL: cachedURL,
            renamedFileName: nil
        )

        #expect(result.finalRemotePath == originalRemote)
        #expect(result.renamed == false)
        #expect(result.usedOverwriteFallback == false)
        let calls = await channel.recordedCalls()
        #expect(calls == [
            .init(method: .upload, remotePath: tempChannelPath, targetPath: nil),
            .init(method: .move, remotePath: tempChannelPath, targetPath: targetChannelPath),
            .init(method: .delete, remotePath: tempChannelPath, targetPath: nil),
        ])
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: originalRemote)
        let record = await cache.record(for: relativePath)
        #expect(record?.size == Int64(newContent.count))
        #expect(record?.offlineRetained == true)
        #expect(record?.lastAccess == 700)
    }

    @Test("成功改名：move 到同目录新文件名；缓存 rekey 到新 remotePath")
    func successWithRenameRekeysCache() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        let newContent = Data("new-content".utf8)
        try newContent.write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: originalRemote,
            localFileURL: cachedURL,
            renamedFileName: "Artist - Title.mp3"
        )

        let finalRemote = "Public/musics/Artist - Title.mp3"
        #expect(result.finalRemotePath == finalRemote)
        #expect(result.renamed == true)
        #expect(result.usedOverwriteFallback == false)
        let calls = await channel.recordedCalls()
        #expect(calls == [
            .init(method: .upload, remotePath: "musics/.Artist - Title.tingfi-tmp-tok.mp3", targetPath: nil),
            .init(method: .move, remotePath: "musics/.Artist - Title.tingfi-tmp-tok.mp3", targetPath: "musics/Artist - Title.mp3"),
            .init(method: .delete, remotePath: "musics/.Artist - Title.tingfi-tmp-tok.mp3", targetPath: nil),
        ])
        let oldRelative = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: originalRemote)
        let newRelative = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: finalRemote)
        let oldRecord = await cache.record(for: oldRelative)
        #expect(oldRecord == nil)
        let newRecord = await cache.record(for: newRelative)
        #expect(newRecord?.size == Int64(newContent.count))
        #expect(FileManager.default.fileExists(
            atPath: WebDAVCacheLayout.fileURL(root: root, baseURL: baseURL, remotePath: finalRemote).path
        ))
    }

    @Test("上传失败：抛原错、清理临时、缓存位置恢复（TagWriter 改名后的缓存文件归位）")
    func uploadFailureCleansTempAndRestoresCache() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        let renamedLocal = cachedURL.deletingLastPathComponent().appendingPathComponent("Artist - Title.mp3")
        try FileManager.default.moveItem(at: cachedURL, to: renamedLocal)
        try Data("new".utf8).write(to: renamedLocal)
        let channel = MockSMBWriteChannel()
        await channel.setUploadError(.smb(.accessDenied))
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: SMBError.accessDenied) {
            _ = try await service.writeBack(
                originalRemotePath: originalRemote,
                localFileURL: renamedLocal,
                renamedFileName: "Artist - Title.mp3"
            )
        }
        let calls = await channel.recordedCalls()
        let renamedTempPath = "musics/.Artist - Title.tingfi-tmp-tok.mp3"
        #expect(calls == [
            .init(method: .upload, remotePath: renamedTempPath, targetPath: nil),
            .init(method: .delete, remotePath: renamedTempPath, targetPath: nil),
        ])
        #expect(FileManager.default.fileExists(atPath: cachedURL.path))
        #expect(!FileManager.default.fileExists(atPath: renamedLocal.path))
    }

    @Test("不改名 + MOVE 目标冲突：降级整文件覆盖成功后 rekey 缓存")
    func collisionWithoutRenameFallsBackToOverwrite() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        let newContent = Data("new-content".utf8)
        try newContent.write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        await channel.setMoveError(.smb(.nameCollision))
        let service = makeService(channel: channel, cache: cache)

        let result = try await service.writeBack(
            originalRemotePath: originalRemote,
            localFileURL: cachedURL,
            renamedFileName: nil
        )

        #expect(result.finalRemotePath == originalRemote)
        #expect(result.renamed == false)
        #expect(result.usedOverwriteFallback == true)
        let calls = await channel.recordedCalls()
        #expect(calls == [
            .init(method: .upload, remotePath: tempChannelPath, targetPath: nil),
            .init(method: .move, remotePath: tempChannelPath, targetPath: targetChannelPath),
            .init(method: .overwrite, remotePath: targetChannelPath, targetPath: nil),
            .init(method: .delete, remotePath: tempChannelPath, targetPath: nil),
        ])
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: originalRemote)
        let record = await cache.record(for: relativePath)
        #expect(record?.size == Int64(newContent.count))
    }

    @Test("改名 + MOVE 目标已存在：失败 targetExists，不覆盖、不留两份")
    func collisionWithRenameFailsTargetExists() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        try Data("new".utf8).write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        await channel.setMoveError(.smb(.nameCollision))
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: SMBWriteError.targetExists) {
            _ = try await service.writeBack(
                originalRemotePath: originalRemote,
                localFileURL: cachedURL,
                renamedFileName: "Artist - Title.mp3"
            )
        }
        let calls = await channel.recordedCalls()
        #expect(!calls.contains { $0.method == .overwrite })
        #expect(calls.contains { $0.method == .delete && $0.remotePath == "musics/.Artist - Title.tingfi-tmp-tok.mp3" })
        let oldRelative = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: originalRemote)
        let oldRecord = await cache.record(for: oldRelative)
        #expect(oldRecord != nil)
    }

    @Test("改名 + 服务器不支持 MOVE：失败 renameNotSupported，不降级覆盖")
    func notSupportedWithRenameFails() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        try Data("new".utf8).write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        await channel.setMoveError(.smb(.notSupported))
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: SMBWriteError.renameNotSupported) {
            _ = try await service.writeBack(
                originalRemotePath: originalRemote,
                localFileURL: cachedURL,
                renamedFileName: "Artist - Title.mp3"
            )
        }
        let calls = await channel.recordedCalls()
        #expect(!calls.contains { $0.method == .overwrite })
        #expect(calls.contains { $0.method == .delete })
    }

    @Test("MOVE 其它错误：原样抛出、不降级覆盖、清理临时并恢复缓存")
    func otherMoveErrorPropagatesWithoutFallback() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        try Data("new".utf8).write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        await channel.setMoveError(.smb(.accessDenied))
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: SMBError.accessDenied) {
            _ = try await service.writeBack(
                originalRemotePath: originalRemote,
                localFileURL: cachedURL,
                renamedFileName: nil
            )
        }
        let calls = await channel.recordedCalls()
        #expect(!calls.contains { $0.method == .overwrite })
        #expect(calls.contains { $0.method == .delete && $0.remotePath == tempChannelPath })
    }

    @Test("取消（上传阶段）：归一 CancellationError、清理临时、恢复缓存")
    func cancellationDuringUpload() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let cachedURL = try await seedCachedFile(cache: cache, remotePath: originalRemote, content: "old")
        try Data("new".utf8).write(to: cachedURL)
        let channel = MockSMBWriteChannel()
        await channel.setUploadError(.cancelled)
        let service = makeService(channel: channel, cache: cache)

        await #expect(throws: CancellationError.self) {
            _ = try await service.writeBack(
                originalRemotePath: originalRemote,
                localFileURL: cachedURL,
                renamedFileName: nil
            )
        }
        let calls = await channel.recordedCalls()
        #expect(calls == [
            .init(method: .upload, remotePath: tempChannelPath, targetPath: nil),
            .init(method: .delete, remotePath: tempChannelPath, targetPath: nil),
        ])
    }

    @Test("纯逻辑：临时路径 / 目标路径 / moveOutcome 分类")
    func planPureLogic() {
        #expect(
            SMBWriteBackPlan.temporaryPath(for: "Public/musics/a.mp3", token: "tok")
                == "Public/musics/.a.tingfi-tmp-tok.mp3"
        )
        #expect(
            SMBWriteBackPlan.targetPath(originalRemotePath: "Public/musics/a.mp3", renamedFileName: "../b.mp3")
                == "Public/musics/b.mp3"
        )
        #expect(SMBWriteBackPlan.allowsDirectOverwriteFallback(
            originalRemotePath: "Public/a.mp3",
            targetPath: "Public/a.mp3"
        ))
        #expect(!SMBWriteBackPlan.allowsDirectOverwriteFallback(
            originalRemotePath: "Public/a.mp3",
            targetPath: "Public/b.mp3"
        ))
        #expect(SMBWriteBackPlan.moveOutcome(forMoveError: nil) == .done)
        #expect(SMBWriteBackPlan.moveOutcome(forMoveError: SMBError.nameCollision) == .fallbackDirectOverwrite)
        #expect(SMBWriteBackPlan.moveOutcome(forMoveError: SMBError.notSupported) == .fallbackDirectOverwrite)
        #expect(SMBWriteBackPlan.moveOutcome(forMoveError: SMBError.cancelled) == .fail(reason: "cancelled"))
        #expect(SMBWriteBackPlan.moveOutcome(forMoveError: SMBError.accessDenied) == .fail(reason: "access_denied"))
    }
}
