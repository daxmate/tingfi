//
//  SMBWriteBackService.swift
//  TingFi
//
//  网络曲库 · SMB 写回编排（2026-12-22），与 WebDAVWriteBackService 同形：
//  上传同目录唯一临时文件 → moveItem 替换目标（libsmb2 固定 replace_if_exist=0）→
//  不改名遇到冲突 / 不支持时降级整文件覆盖 → best-effort 删临时 → 缓存 rekey。
//  - 改名：目标必须不存在（同名冲突 / 不支持 MOVE 都失败，不退回直接覆盖，不留新旧两份）。
//  - 失败 / 取消：清理临时文件、缓存恢复写前布局（restoreLocalFileAfterFailedWriteBack）、
//    不动库行、不掩盖原错误（取消归一到 CancellationError）。
//  - 成功：缓存按最终 remotePath rekey（复用 WebDAVCacheStore 现有入口，SMB cache 根 + share 前缀口径），
//    返回最终 remotePath；库行改名迁移由 SMBLibraryRename 唯一入口负责（调用方成功后才调）。
//

import Foundation

/// SMB 写通道抽象（生产 = SMBClient actor；测试注入 mock）。参数均为**相对共享根**的明文路径。
protocol SMBWriteChannel: Sendable {
    func upload(remotePath: String, fileURL: URL) async throws
    func overwrite(remotePath: String, fileURL: URL) async throws
    func move(from: String, to: String) async throws
    func delete(remotePath: String) async throws
}

struct SMBWriteBackResult: Equatable, Sendable {
    /// 写回成功后的最终远端路径（带 share 前缀；改名时为同目录新文件名）。
    let finalRemotePath: String
    /// 是否走了整文件覆盖降级（不改名 + MOVE 不可替换）。
    let usedOverwriteFallback: Bool
    /// 远端路径是否改名。
    let renamed: Bool
}

struct SMBWriteBackService: Sendable {
    let channel: any SMBWriteChannel
    let cache: WebDAVCacheStore
    let baseURL: URL
    /// 当前共享名（remotePath 的 share 前缀，用于转 share-relative 给通道）。
    let share: String
    let makeToken: @Sendable () -> String

    init(
        channel: any SMBWriteChannel,
        cache: WebDAVCacheStore,
        baseURL: URL,
        share: String,
        makeToken: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.channel = channel
        self.cache = cache
        self.baseURL = baseURL
        self.share = share
        self.makeToken = makeToken
    }

    /// 执行写回。
    /// - Parameters:
    ///   - originalRemotePath: 原远端路径（带 share 前缀）
    ///   - localFileURL: TagWriter 写完后的本地缓存文件
    ///   - renamedFileName: nil = 不改名；非 nil = 同目录新文件名（取末段）
    func writeBack(
        originalRemotePath: String,
        localFileURL: URL,
        renamedFileName: String?
    ) async throws -> SMBWriteBackResult {
        if Task.isCancelled { throw CancellationError() }
        let originalRemote = WebDAVCacheLayout.normalize(originalRemotePath)
        let targetRemotePath = SMBWriteBackPlan.targetPath(
            originalRemotePath: originalRemote,
            renamedFileName: renamedFileName
        )
        let tempRemotePath = SMBWriteBackPlan.temporaryPath(for: targetRemotePath, token: makeToken())
        let targetChannelPath = SMBIdentity.shareRelativePath(share: share, remotePath: targetRemotePath)
        let tempChannelPath = SMBIdentity.shareRelativePath(share: share, remotePath: tempRemotePath)
        guard let targetChannelPath, !targetChannelPath.isEmpty,
              let tempChannelPath, !tempChannelPath.isEmpty
        else {
            throw SMBWriteError.invalidPath
        }
        let renamed = targetRemotePath != originalRemote
        AppLog.info(.scrape, "📤 [SMB 写回] upload temp original=\(originalRemote) target=\(targetRemotePath)")

        do {
            try await channel.upload(remotePath: tempChannelPath, fileURL: localFileURL)
        } catch {
            if isCancellation(error) {
                await cleanupTemp(tempChannelPath)
                await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemote)
                throw CancellationError()
            }
            AppLog.warn(.scrape, "⚠️ [SMB 写回] 上传临时文件失败 \(tempChannelPath): \(error)")
            await cleanupTemp(tempChannelPath)
            await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemote)
            throw error
        }

        var usedFallback = false
        do {
            try await channel.move(from: tempChannelPath, to: targetChannelPath)
        } catch {
            switch SMBWriteBackPlan.moveOutcome(forMoveError: error) {
            case .done:
                break
            case .fallbackDirectOverwrite:
                guard SMBWriteBackPlan.allowsDirectOverwriteFallback(
                    originalRemotePath: originalRemote,
                    targetPath: targetRemotePath
                ) else {
                    await cleanupTemp(tempChannelPath)
                    await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemote)
                    if isCancellation(error) { throw CancellationError() }
                    if let smbError = error as? SMBError {
                        switch smbError {
                        case .notSupported:
                            throw SMBWriteError.renameNotSupported
                        case .nameCollision:
                            throw SMBWriteError.targetExists
                        default:
                            break
                        }
                    }
                    AppLog.warn(.scrape, "⚠️ [SMB 写回] 改名 MOVE 失败且无法覆盖降级 target=\(targetChannelPath): \(error)")
                    throw error
                }
                usedFallback = true
                AppLog.info(.scrape, "🔁 [SMB 写回] 不改名且 MOVE 不可覆盖，降级整文件覆盖 target=\(targetChannelPath)")
                do {
                    try await channel.overwrite(remotePath: targetChannelPath, fileURL: localFileURL)
                } catch {
                    if isCancellation(error) {
                        await cleanupTemp(tempChannelPath)
                        await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemote)
                        throw CancellationError()
                    }
                    await cleanupTemp(tempChannelPath)
                    AppLog.warn(.scrape, "⚠️ [SMB 写回] 降级覆盖失败 \(targetChannelPath): \(error)")
                    await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemote)
                    throw error
                }
            case .fail(let reason):
                await cleanupTemp(tempChannelPath)
                AppLog.warn(.scrape, "⚠️ [SMB 写回] MOVE 失败 target=\(targetChannelPath) reason=\(reason)")
                await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemote)
                if isCancellation(error) { throw CancellationError() }
                throw error
            }
        }

        // 临时文件清理 best-effort：失败只记日志，不掩盖主结果
        await cleanupTemp(tempChannelPath)

        let newSize = localFileSize(at: localFileURL)
        do {
            let outcome = try await cache.rekeyAfterTagWrite(
                baseURL: baseURL,
                oldRemotePath: originalRemote,
                newRemotePath: targetRemotePath,
                localFileURL: localFileURL,
                newSize: newSize
            )
            AppLog.info(.scrape, "✅ [SMB 写回] 完成 final=\(targetRemotePath) cache=\(outcome)")
        } catch {
            // 服务器已写成功：缓存映射失败只记日志，不把成功改判失败
            AppLog.warn(.scrape, "⚠️ [SMB 写回] 缓存 rekey 失败（服务器已写入 \(targetRemotePath)）: \(error)")
        }

        return SMBWriteBackResult(
            finalRemotePath: targetRemotePath,
            usedOverwriteFallback: usedFallback,
            renamed: renamed
        )
    }

    private func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let smbError = error as? SMBError, smbError == .cancelled { return true }
        return false
    }

    private func restoreLocalCacheIfNeeded(localFileURL: URL, originalRemotePath: String) async {
        await cache.restoreLocalFileAfterFailedWriteBack(
            baseURL: baseURL,
            remotePath: originalRemotePath,
            localFileURL: localFileURL
        )
    }

    private func cleanupTemp(_ tempChannelPath: String) async {
        do {
            try await channel.delete(remotePath: tempChannelPath)
        } catch {
            AppLog.info(.scrape, "🧹 [SMB 写回] 临时文件清理失败（忽略） \(tempChannelPath): \(error)")
        }
    }

    private func localFileSize(at url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return 0 }
        return max(0, size)
    }
}
