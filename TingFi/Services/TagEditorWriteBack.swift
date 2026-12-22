//
//  TagEditorWriteBack.swift
//  TingFi
//
//  网络曲库 · 主曲库「编辑标签 / 刮削」保存执行唯一入口（2026-12-22）。
//
//  - 本地曲目：仍走 TagWriterService.writeTags（原路径不变，视图不再直接调用）。
//  - WebDAV：缓存副本（命中直接用；未命中用 WebDAVDownloader 下载落缓存）→ TagWriter 写缓存 →
//    WebDAVWriteBackService 上传替换（缓存 rekey 在其内）→ 改名迁移 WebDAVLibraryRename →
//    refreshMetadataAndReturnPlayableTrack 刷新该行元数据。
//  - SMB：缓存副本（SMBCacheDownload 下载落缓存）→ TagWriter 写缓存 → SMBWriteBackService
//    上传临时 + moveItem / 不改名整文件覆盖降级 → 改名迁移 SMBLibraryRename → 刷新元数据。
//  - 写回期间持有 WebDAVDownloadGate（WebDAV / SMB 共用同一进程闸门 + 同 key 串行），
//    避免与播放预取 / 下载并发改同一缓存文件。
//  - 网络写回失败 / 取消：本地缓存内容从写前备份恢复、不动库行、错误原样抛出。
//  - 不新增第二份 TagWriter / 下载 / 缓存 / 闸门实现，全部复用既有服务。
//

import Foundation

/// 网络曲目写回成功结果（视图层据此跟随播放上下文 + 刷新列表）。
struct TagEditorNetworkWriteBackOutcome: Sendable {
    let renamed: Bool
    let oldStableId: String
    let finalStableId: String
    let finalRemotePath: String
}

// MARK: - 错误文案

/// 分流失败 / 网络写回错误的统一文案映射（视图层只用这一个入口）。
enum TagEditorSaveErrorPresentation {
    static func messageKey(for error: any Error) -> String? {
        if let routeError = error as? TagEditorSaveRouteError {
            return routeError.messageKey
        }
        if let writeError = error as? SMBWriteError {
            return writeError.messageKey
        }
        if error is WebDAVWriteError || error is WebDAVDownloadError || error is WebDAVError
            || error is WebDAVTrackLocatorError {
            return WebDAVErrorPresentation.messageKey(for: error)
        }
        if let smbError = error as? SMBError {
            return SMBStrings.errorKey(for: smbError)
        }
        if error is SMBTrackLocatorError {
            return "smb_error_invalid_track"
        }
        return nil
    }

    static func message(for error: any Error) -> String? {
        messageKey(for: error).map { $0.localized }
    }
}

/// 分流失败作为可抛错误（错误文案走本地化）。
struct TagEditorSaveRouteError: Error, Equatable, Sendable, LocalizedError {
    let failure: TagEditorSaveRouteFailure

    init(_ failure: TagEditorSaveRouteFailure) {
        self.failure = failure
    }

    var messageKey: String {
        switch failure {
        case .unsupportedSource: return "tag_editor_route_unsupported_source"
        case .invalidStableID: return "tag_editor_route_invalid_stable_id"
        case .missingServer: return "tag_editor_route_missing_server"
        case .invalidRemotePath: return "tag_editor_route_invalid_remote_path"
        }
    }

    var errorDescription: String? {
        messageKey.localized
    }
}

enum TagEditorWriteBack {
    // MARK: - 本地写标签唯一入口

    /// 主曲库编辑器的 TagWriter 唯一调用点（形状守卫白名单只留本函数）。
    static func writeTags(to url: URL, request: TagWriteRequest) throws -> TagWriteResult {
        try TagWriterService.writeTags(to: url, request: request)
    }

    // MARK: - WebDAV

    static func performWebDAV(
        track: Track,
        target: WebDAVTagWriteBackTarget,
        request: TagWriteRequest
    ) async throws -> TagEditorNetworkWriteBackOutcome {
        let env = WebDAVPlaybackEnvironment.live()
        guard let server = env.settings.servers.first(where: { $0.id == target.server.id }) else {
            throw TagEditorSaveRouteError(.missingServer)
        }
        let baseURL = target.baseURL
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: target.remotePath)
        let config = try WebDAVSettingsValidator.makeConfig(server)
        let password = ((try? env.credentials.loadPassword(for: server.id)) ?? nil) ?? ""

        try await ensureWebDAVCache(
            track: track,
            target: target,
            config: config,
            password: password,
            environment: env,
            relativePath: relativePath
        )

        await env.gate.acquire(relativePath)
        do {
            guard let localURL = await env.cache.cachedURL(
                baseURL: baseURL,
                remotePath: target.remotePath
            ) else {
                throw WebDAVTrackLocatorError.invalidTrack
            }
            let outcome = try await performLockedWebDAV(
                track: track,
                target: target,
                request: request,
                localURL: localURL,
                config: config,
                password: password,
                environment: env
            )
            await env.gate.release(relativePath)
            return outcome
        } catch {
            await env.gate.release(relativePath)
            throw error
        }
    }

    private static func ensureWebDAVCache( // swiftlint:disable:this function_parameter_count
        track: Track,
        target: WebDAVTagWriteBackTarget,
        config: WebDAVConfig,
        password: String,
        environment: WebDAVPlaybackEnvironment,
        relativePath: String
    ) async throws {
        if await environment.cache.cachedURL(baseURL: target.baseURL, remotePath: target.remotePath) != nil {
            return
        }
        let downloader = try WebDAVDownloader(
            config: config,
            password: password,
            cache: environment.cache,
            gate: environment.gate
        )
        let entry = WebDAVEntry(
            href: target.remotePath,
            displayName: (target.remotePath as NSString).lastPathComponent,
            isDirectory: false,
            contentLength: track.fileSize,
            lastModified: nil,
            contentType: nil
        )
        _ = try await downloader.download(
            entry: entry,
            remotePath: target.remotePath,
            offlineRetained: environment.settings.offlineRetain
        ) { _, _ in }
        _ = try? await environment.cache.evictIfNeeded(
            limit: environment.settings.cacheLimitBytes,
            protecting: [relativePath]
        )
    }

    private static func performLockedWebDAV( // swiftlint:disable:this function_parameter_count
        track: Track,
        target: WebDAVTagWriteBackTarget,
        request: TagWriteRequest,
        localURL: URL,
        config: WebDAVConfig,
        password: String,
        environment: WebDAVPlaybackEnvironment
    ) async throws -> TagEditorNetworkWriteBackOutcome {
        let backup = makeBackup(of: localURL)
        let writeOutcome: TagWriteResult
        do {
            writeOutcome = try writeTags(to: localURL, request: request)
        } catch {
            restoreBackup(backup, to: localURL, extraURL: nil)
            throw error
        }
        let client = try WebDAVClient(config: config, password: password)
        let writeBack = WebDAVWriteBackService(channel: client, cache: environment.cache, baseURL: target.baseURL)
        let writeResult: WebDAVWriteBackResult
        do {
            writeResult = try await writeBack.writeBack(
                originalRemotePath: target.remotePath,
                localFileURL: writeOutcome.finalURL,
                renamedFileName: writeOutcome.renamed ? writeOutcome.finalURL.lastPathComponent : nil
            )
        } catch {
            restoreBackup(backup, to: localURL, extraURL: writeOutcome.finalURL)
            throw error
        }
        removeBackup(backup)

        // 服务器已写成功：后续库行 / 元数据刷新失败不再回滚服务器与缓存
        let finalStableId: String
        if writeResult.renamed {
            if let migrated = try WebDAVLibraryRename.applySuccessfulRename(
                baseURL: target.baseURL,
                oldRemotePath: target.remotePath,
                newRemotePath: writeResult.finalRemotePath,
                database: .shared
            ) {
                finalStableId = migrated
            } else {
                finalStableId = WebDAVLibraryIdentity.stableID(
                    baseURL: target.baseURL,
                    remotePath: writeResult.finalRemotePath
                )
            }
        } else {
            finalStableId = track.stableId
        }
        await refreshMetadata(
            stableId: finalStableId,
            remotePath: writeResult.finalRemotePath,
            baseURL: target.baseURL,
            cache: environment.cache
        )
        return TagEditorNetworkWriteBackOutcome(
            renamed: writeResult.renamed,
            oldStableId: track.stableId,
            finalStableId: finalStableId,
            finalRemotePath: writeResult.finalRemotePath
        )
    }

    // MARK: - SMB

    static func performSMB(
        track: Track,
        target: SMBTagWriteBackTarget,
        request: TagWriteRequest
    ) async throws -> TagEditorNetworkWriteBackOutcome {
        let env = SMBPlaybackEnvironment.live()
        guard let server = env.settings.servers.first(where: { $0.id == target.server.id }) else {
            throw TagEditorSaveRouteError(.missingServer)
        }
        let password = env.credentials.resolvedPassword(input: "", for: server)
        let config = try server.makeConnectionConfiguration()
        let client = SMBClient(configuration: config, password: password)
        let downloader: any SMBFileDownloading = client
        let relativePath = WebDAVCacheLayout.relativePath(baseURL: target.baseURL, remotePath: target.remotePath)

        await env.gate.acquire(relativePath)
        do {
            var localURL = await env.cache.cachedURL(baseURL: target.baseURL, remotePath: target.remotePath)
            if localURL == nil {
                let result = try await SMBCacheDownload.downloadToCache(
                    client: downloader,
                    cache: env.cache,
                    request: SMBCacheDownload.Request(
                        baseURL: target.baseURL,
                        cacheRemotePath: target.remotePath,
                        smbRemotePath: target.smbPath,
                        expectedSize: track.fileSize,
                        offlineRetain: env.offlineRetain
                    )
                )
                localURL = result.url
                _ = try? await env.cache.evictIfNeeded(
                    limit: env.cacheLimitBytes,
                    protecting: [relativePath]
                )
            }
            guard let lockedLocal = localURL else {
                throw SMBTrackLocatorError.invalidTrack
            }
            let outcome = try await performLockedSMB(
                track: track,
                target: target,
                request: request,
                localURL: lockedLocal,
                server: server,
                channel: client,
                environment: env
            )
            await env.gate.release(relativePath)
            return outcome
        } catch {
            await env.gate.release(relativePath)
            throw error
        }
    }

    private static func performLockedSMB( // swiftlint:disable:this function_parameter_count
        track: Track,
        target: SMBTagWriteBackTarget,
        request: TagWriteRequest,
        localURL: URL,
        server: SMBServer,
        channel: any SMBWriteChannel,
        environment: SMBPlaybackEnvironment
    ) async throws -> TagEditorNetworkWriteBackOutcome {
        let backup = makeBackup(of: localURL)
        let writeOutcome: TagWriteResult
        do {
            writeOutcome = try writeTags(to: localURL, request: request)
        } catch {
            restoreBackup(backup, to: localURL, extraURL: nil)
            throw error
        }
        let writeBack = SMBWriteBackService(
            channel: channel,
            cache: environment.cache,
            baseURL: target.baseURL,
            share: server.share
        )
        let writeResult: SMBWriteBackResult
        do {
            writeResult = try await writeBack.writeBack(
                originalRemotePath: target.remotePath,
                localFileURL: writeOutcome.finalURL,
                renamedFileName: writeOutcome.renamed ? writeOutcome.finalURL.lastPathComponent : nil
            )
        } catch {
            restoreBackup(backup, to: localURL, extraURL: writeOutcome.finalURL)
            throw error
        }
        removeBackup(backup)

        let finalStableId: String
        if writeResult.renamed {
            if let migrated = try SMBLibraryRename.applySuccessfulRename(
                baseURL: target.baseURL,
                oldRemotePath: target.remotePath,
                newRemotePath: writeResult.finalRemotePath,
                database: .shared
            ) {
                finalStableId = migrated
            } else {
                finalStableId = SMBIdentity.stableID(
                    baseURL: target.baseURL,
                    remotePath: writeResult.finalRemotePath
                )
            }
        } else {
            finalStableId = track.stableId
        }
        await refreshMetadata(
            stableId: finalStableId,
            remotePath: writeResult.finalRemotePath,
            baseURL: target.baseURL,
            cache: environment.cache
        )
        return TagEditorNetworkWriteBackOutcome(
            renamed: writeResult.renamed,
            oldStableId: track.stableId,
            finalStableId: finalStableId,
            finalRemotePath: writeResult.finalRemotePath
        )
    }

    // MARK: - 共享辅助

    private static func refreshMetadata(
        stableId: String,
        remotePath: String,
        baseURL: URL,
        cache: WebDAVCacheStore
    ) async {
        guard let row = try? DatabaseManager.shared.getTrack(byStableId: stableId),
              let cached = await cache.cachedURL(baseURL: baseURL, remotePath: remotePath)
        else { return }
        _ = await WebDAVTrackLocator.refreshMetadataAndReturnPlayableTrack(
            row,
            localURL: cached,
            fileChanged: true,
            database: .shared
        )
    }

    private static func makeBackup(of url: URL) -> URL? {
        let backup = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-tagwriteback-\(UUID().uuidString).bak")
        do {
            try FileManager.default.copyItem(at: url, to: backup)
            return backup
        } catch {
            AppLog.warn(.scrape, "⚠️ [网络标签写回] 缓存备份失败（失败时无法恢复内容）: \(error)")
            return nil
        }
    }

    private static func restoreBackup(_ backup: URL?, to original: URL, extraURL: URL?) {
        let fm = FileManager.default
        if let extraURL, extraURL.standardizedFileURL != original.standardizedFileURL {
            try? fm.removeItem(at: extraURL)
        }
        guard let backup, fm.fileExists(atPath: backup.path) else { return }
        try? fm.removeItem(at: original)
        try? fm.copyItem(at: backup, to: original)
        try? fm.removeItem(at: backup)
    }

    private static func removeBackup(_ backup: URL?) {
        guard let backup else { return }
        try? FileManager.default.removeItem(at: backup)
    }
}
