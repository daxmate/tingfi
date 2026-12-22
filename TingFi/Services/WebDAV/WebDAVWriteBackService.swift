//
//  WebDAVWriteBackService.swift
//  TingFi
//
//  网络曲库 · 刮削写回编排（2026-12-22）。
//
//  顺序（用户拍板）：PUT temp → MOVE temp→target(overwrite:false) → 405/501 且不改名时降级 PUT target
//  → best-effort DELETE temp（失败忽略，不掩盖主结果）。改名 + MOVE 不支持 = 失败
//  （不直接 PUT，避免服务器留下新旧两份）。
//  - 成功：本地缓存按最终 remotePath rekey（改名迁移；不改名更新 size / lastAccess），返回最终 remotePath。
//  - 失败：缓存保持原 key、不迁移；抛分类错误并写 AppLog。
//

import Foundation

/// 写通道抽象（生产实现 = WebDAVClient actor；测试注入 mock）。
protocol WebDAVWriteChannel: Sendable {
    func put(remotePath: String, fileURL: URL, contentType: String?) async throws
    func move(from: String, to: String, overwrite: Bool) async throws
    func delete(remotePath: String) async throws
}

extension WebDAVClient: WebDAVWriteChannel {}

struct WebDAVWriteBackResult: Equatable, Sendable {
    /// 写回成功后的最终远端路径（改名时为同目录新文件名）。
    let finalRemotePath: String
    /// 是否走了 MOVE 不支持时的直接 PUT 降级。
    let usedDirectPutFallback: Bool
    /// 远端路径是否改名。
    let renamed: Bool
}

struct WebDAVWriteBackService: Sendable {
    let channel: any WebDAVWriteChannel
    let cache: WebDAVCacheStore
    let baseURL: URL
    let makeToken: @Sendable () -> String

    init(
        channel: any WebDAVWriteChannel,
        cache: WebDAVCacheStore,
        baseURL: URL,
        makeToken: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.channel = channel
        self.cache = cache
        self.baseURL = baseURL
        self.makeToken = makeToken
    }

    /// 执行写回。
    /// - Parameters:
    ///   - originalRemotePath: 原远端路径（相对 base 的明文路径）
    ///   - localFileURL: TagWriter 写完后的本地文件
    ///   - renamedFileName: nil = 不改名；非 nil = 同目录新文件名（取末段）
    ///   - contentType: 可选 Content-Type
    func writeBack(
        originalRemotePath: String,
        localFileURL: URL,
        renamedFileName: String?,
        contentType: String? = nil
    ) async throws -> WebDAVWriteBackResult {
        if Task.isCancelled { throw CancellationError() }
        let targetPath = WebDAVWriteBackPlan.targetPath(
            originalRemotePath: originalRemotePath,
            renamedFileName: renamedFileName
        )
        let tempPath = WebDAVWriteBackPlan.temporaryPath(for: targetPath, token: makeToken())
        let renamed = targetPath != originalRemotePath
        AppLog.info(.scrape, "📤 [WebDAV 写回] PUT temp original=\(originalRemotePath) target=\(targetPath)")

        do {
            try await channel.put(remotePath: tempPath, fileURL: localFileURL, contentType: contentType)
        } catch {
            AppLog.warn(.scrape, "⚠️ [WebDAV 写回] PUT 临时文件失败 \(tempPath): \(error)")
            await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemotePath)
            throw error
        }

        var usedFallback = false
        do {
            try await channel.move(from: tempPath, to: targetPath, overwrite: false)
        } catch {
            switch WebDAVWriteBackPlan.moveOutcome(forMoveError: error) {
            case .done:
                break
            case .fallbackDirectPut:
                // 只有不改名才允许降级直接 PUT 覆盖原目标；改名时直接 PUT 会留下新旧两份 → 失败
                guard WebDAVWriteBackPlan.allowsDirectPutFallback(
                    originalRemotePath: originalRemotePath,
                    targetPath: targetPath
                ) else {
                    await cleanupTemp(tempPath)
                    AppLog.warn(
                        .scrape,
                        "⚠️ [WebDAV 写回] MOVE 不支持且已改名，禁止降级直接 PUT target=\(targetPath)"
                    )
                    await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemotePath)
                    throw WebDAVWriteError.renameNotSupported
                }
                // MOVE 不支持（405/501）且不改名：降级直接 PUT 覆盖目标（旧临时文件稍后 best-effort 清掉）
                usedFallback = true
                AppLog.info(.scrape, "🔁 [WebDAV 写回] MOVE 不支持且不改名，降级直接 PUT target=\(targetPath)")
                do {
                    try await channel.put(remotePath: targetPath, fileURL: localFileURL, contentType: contentType)
                } catch {
                    await cleanupTemp(tempPath)
                    AppLog.warn(.scrape, "⚠️ [WebDAV 写回] 降级 PUT 失败 \(targetPath): \(error)")
                    await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemotePath)
                    throw error
                }
            case .fail(let reason):
                await cleanupTemp(tempPath)
                AppLog.warn(.scrape, "⚠️ [WebDAV 写回] MOVE 失败 target=\(targetPath) reason=\(reason)")
                await restoreLocalCacheIfNeeded(localFileURL: localFileURL, originalRemotePath: originalRemotePath)
                if error is CancellationError { throw CancellationError() }
                throw error
            }
        }

        // 临时文件清理 best-effort：失败只记日志，不掩盖主结果
        await cleanupTemp(tempPath)

        let newSize = localFileSize(at: localFileURL)
        do {
            let outcome = try await cache.rekeyAfterTagWrite(
                baseURL: baseURL,
                oldRemotePath: originalRemotePath,
                newRemotePath: targetPath,
                localFileURL: localFileURL,
                newSize: newSize
            )
            AppLog.info(.scrape, "✅ [WebDAV 写回] 完成 final=\(targetPath) cache=\(outcome)")
        } catch {
            // 服务器已写成功：缓存映射失败只记日志，不把成功改判失败
            AppLog.warn(.scrape, "⚠️ [WebDAV 写回] 缓存 rekey 失败（服务器已写入 \(targetPath)）: \(error)")
        }

        return WebDAVWriteBackResult(
            finalRemotePath: targetPath,
            usedDirectPutFallback: usedFallback,
            renamed: renamed
        )
    }

    private func restoreLocalCacheIfNeeded(localFileURL: URL, originalRemotePath: String) async {
        await cache.restoreLocalFileAfterFailedWriteBack(
            baseURL: baseURL,
            remotePath: originalRemotePath,
            localFileURL: localFileURL
        )
    }

    private func cleanupTemp(_ tempPath: String) async {
        do {
            try await channel.delete(remotePath: tempPath)
        } catch {
            AppLog.info(.scrape, "🧹 [WebDAV 写回] 临时文件清理失败（忽略） \(tempPath): \(error)")
        }
    }

    private func localFileSize(at url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return 0 }
        return max(0, size)
    }
}
