//
//  WebDAVScrapeService.swift
//  TingFi
//
//  网络曲库 · 曲目刮削 + 写回（2026-12-22）。
//
//  唯一实现复用（不造第二份）：
//  - 候选取数：ScrapeBatchService.scrapeSources（单源失败返回空，绝不 throw）
//  - 合并/字段映射：ScrapeLogic.mergedCandidates / fieldValues(from:) / makeTagWriteRequest
//  - 源顺序：ScrapeSource.resolvedOrder(from: settings.scrapingSourceOrder)
//  - 封面：ScrapeCoverLoader.loadCoverData（失败跳过只记日志）
//  - 读标签：AudioMetadataParser.parseMetadata；写标签/改名：TagWriterService.writeTags + TagRenameLogic
//  - 写回：WebDAVWriteBackService（PUT temp → MOVE → 降级 PUT → 清理；缓存 rekey）
//
//  单曲：下载到缓存 → 读 title/artist → 三源搜索 → 用户选定候选 → 写标签（按设置模板改名）→ 写回。
//  整批：当前目录音频顺序处理（**不递归**）；每首取首个候选（与既有批量口径一致，不设置信度门槛）；
//  单文件失败不中断；支持取消与进度回调。
//

import Foundation

// MARK: - 结果形状

/// 单曲候选搜索结果（含本地缓存文件，选定候选后直接复用，不重复下载）。
struct WebDAVScrapeSearchResult: Sendable {
    let remotePath: String
    let localURL: URL
    let query: String
    let sourceOrder: [ScrapeSource]
    let candidatesBySource: [ScrapeSource: [ScrapeCandidate]]

    /// 按设置源顺序合并后的候选（展示/选取口径与既有候选一致）。
    var orderedCandidates: [ScrapeCandidate] {
        ScrapeLogic.mergedCandidates(sources: candidatesBySource, sourceOrder: sourceOrder)
    }
}

struct WebDAVScrapeWriteResult: Equatable, Sendable {
    let originalRemotePath: String
    let finalRemotePath: String
    let writtenFields: [String]
    let candidateCount: Int
    let renamed: Bool
    let usedDirectPutFallback: Bool
}

struct WebDAVScrapeBatchResult: Equatable, Sendable {
    let originalRemotePath: String
    let finalRemotePath: String?
    /// "written" | "skipped" | "failed"
    let status: String
    let reason: String
    let writtenFields: [String]
    let candidateCount: Int
}

struct WebDAVScrapeBatchProgress: Equatable, Sendable {
    let done: Int
    let total: Int
    let currentFileName: String
}

enum WebDAVScrapeError: Error, Equatable, Sendable {
    case noWritableFields
}

/// 设置快照（Sendable 跨并发域用；不让 DeleteSettings 直接进 @Sendable 闭包）。
struct WebDAVScrapeSettings: Sendable, Equatable {
    var renameTemplate: String
    var sourceOrder: [String]
}

// MARK: - 服务

struct WebDAVScrapeService: Sendable {
    typealias Download = @Sendable (WebDAVEntry, String) async throws -> URL
    typealias SourceSearch = ScrapeBatchService.ScrapeSourceSearch
    typealias CoverLoad = @Sendable (URL) async -> Data?
    typealias TagWrite = @Sendable (URL, TagWriteRequest) throws -> WebDAVScrapeTagWriteOutcome
    typealias MetadataRead = @Sendable (URL) async -> WebDAVScrapeFileTags
    typealias SettingsRead = @Sendable () -> WebDAVScrapeSettings

    let baseURL: URL
    let writeBack: WebDAVWriteBackService
    let download: Download
    let search: SourceSearch
    let coverLoad: CoverLoad
    let writeTags: TagWrite
    let readMetadata: MetadataRead
    let readSettings: SettingsRead
    let sleep: @Sendable (TimeInterval) async throws -> Void

    init(
        baseURL: URL,
        writeBack: WebDAVWriteBackService,
        download: @escaping Download,
        search: @escaping SourceSearch = ScrapeBatchService.liveSearch,
        coverLoad: @escaping CoverLoad = { url in
            await ScrapeCoverLoader.loadCoverData(from: url)
        },
        writeTags: @escaping TagWrite = { url, request in
            let result = try TagWriterService.writeTags(to: url, request: request)
            return WebDAVScrapeTagWriteOutcome(
                finalURL: result.finalURL,
                renamed: result.renamed,
                wroteCover: result.wroteCover
            )
        },
        readMetadata: @escaping MetadataRead = { url in
            guard let metadata = try? await AudioMetadataParser.parseMetadata(from: url) else {
                return WebDAVScrapeFileTags(title: nil, artist: nil)
            }
            return WebDAVScrapeFileTags(title: metadata.title, artist: metadata.artist)
        },
        readSettings: @escaping SettingsRead = {
            let settings = DeleteSettings.load()
            return WebDAVScrapeSettings(
                renameTemplate: settings.scrapingRenameTemplate,
                sourceOrder: settings.scrapingSourceOrder
            )
        },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.baseURL = baseURL
        self.writeBack = writeBack
        self.download = download
        self.search = search
        self.coverLoad = coverLoad
        self.writeTags = writeTags
        self.readMetadata = readMetadata
        self.readSettings = readSettings
        self.sleep = sleep
    }

    // MARK: - 单曲

    /// 下载到缓存 → 读当前 title/artist（失败用 nil）→ 三源搜索 → 合并候选（源顺序取设置）。
    func searchCandidates(entry: WebDAVEntry, remotePath: String) async throws -> WebDAVScrapeSearchResult {
        if Task.isCancelled { throw CancellationError() }
        let localURL = try await download(entry, remotePath)
        if Task.isCancelled { throw CancellationError() }

        let tags = await readMetadata(localURL)
        let query = ScrapeLogic.searchQuery(title: tags.title, fileName: entry.displayName)
        let settings = readSettings()
        let sourceOrder = ScrapeSource.resolvedOrder(from: settings.sourceOrder)
        AppLog.info(.scrape, "🔍 [WebDAV 刮削] 搜索 query=\\(query) file=\\(entry.displayName)")

        let sources = await ScrapeBatchService.scrapeSources(
            query: query,
            artist: tags.artist ?? "",
            search: search
        )
        if Task.isCancelled { throw CancellationError() }
        return WebDAVScrapeSearchResult(
            remotePath: remotePath,
            localURL: localURL,
            query: query,
            sourceOrder: sourceOrder,
            candidatesBySource: sources
        )
    }

    /// 用户选定候选 → 字段映射 → 封面 → 写标签（按设置模板改名）→ 写回服务器。
    func writeSelectedCandidate(
        _ candidate: ScrapeCandidate,
        searchResult: WebDAVScrapeSearchResult
    ) async throws -> WebDAVScrapeWriteResult {
        let settings = readSettings()
        let values = ScrapeLogic.fieldValues(from: candidate)
        guard !values.isEmpty else { throw WebDAVScrapeError.noWritableFields }
        let request = ScrapeLogic.makeTagWriteRequest(
            values: values,
            renameTemplate: settings.renameTemplate
        )
        var wroteCover = false
        let coverData: Data?
        if let coverURL = values.coverURL {
            coverData = await coverLoad(coverURL)
        } else {
            coverData = nil
        }
        var finalRequest = request
        if let coverData {
            finalRequest.coverData = coverData
            wroteCover = true
        } else if values.coverURL != nil {
            AppLog.warn(.scrape, "⚠️ [WebDAV 刮削] 封面下载失败（跳过封面） \(values.coverURL?.absoluteString ?? "")")
        }

        let writeOutcome = try writeTags(searchResult.localURL, finalRequest)
        let renamedName = writeOutcome.renamed ? writeOutcome.finalURL.lastPathComponent : nil
        let writeBackResult = try await writeBack.writeBack(
            originalRemotePath: searchResult.remotePath,
            localFileURL: writeOutcome.finalURL,
            renamedFileName: renamedName
        )
        let writtenFields = values.writtenFieldNames(coverWritten: wroteCover)
        AppLog.info(
            .scrape,
            "✅ [WebDAV 刮削] 单曲写回完成 \(searchResult.remotePath) → \(writeBackResult.finalRemotePath) fields=\(writtenFields)"
        )
        return WebDAVScrapeWriteResult(
            originalRemotePath: searchResult.remotePath,
            finalRemotePath: writeBackResult.finalRemotePath,
            writtenFields: writtenFields,
            candidateCount: searchResult.orderedCandidates.count,
            renamed: writeBackResult.renamed,
            usedDirectPutFallback: writeBackResult.usedDirectPutFallback
        )
    }

    // MARK: - 整批（当前目录，不递归）

    /// 当前目录音频条目顺序处理；每首取按源顺序合并后的第一个候选；单文件失败不中断；可取消。
    func runBatch(
        entries: [WebDAVEntry],
        currentPath: String,
        batchEnabled: Bool,
        progress: @escaping @MainActor @Sendable (WebDAVScrapeBatchProgress) -> Void
    ) async throws -> [WebDAVScrapeBatchResult] {
        guard batchEnabled else { throw ScrapeBatchError.disabled }
        let audioEntries = WebDAVPath.audioFiles(in: entries)
        let settings = readSettings()
        let sourceOrder = ScrapeSource.resolvedOrder(from: settings.sourceOrder)
        let total = audioEntries.count
        var results: [WebDAVScrapeBatchResult] = []

        for (index, entry) in audioEntries.enumerated() {
            try Task.checkCancellation()
            if index > 0 {
                try await sleep(ScrapeLogic.batchSleepSeconds)
            }
            try Task.checkCancellation()
            let remotePath = WebDAVPath.remotePath(
                for: entry,
                basePath: baseURL.path,
                currentPath: currentPath
            )
            let progressItem = WebDAVScrapeBatchProgress(
                done: index,
                total: total,
                currentFileName: entry.displayName
            )
            await progress(progressItem)
            let result = try await processBatchEntry(
                entry: entry,
                remotePath: remotePath,
                settings: settings,
                sourceOrder: sourceOrder
            )
            results.append(result)
            await progress(WebDAVScrapeBatchProgress(
                done: index + 1,
                total: total,
                currentFileName: entry.displayName
            ))
            // 源查询内部吞错（含取消）→ 每首处理后必须再查取消，不把取消当 failed/skipped
            try Task.checkCancellation()
        }
        return results
    }

    private func processBatchEntry(
        entry: WebDAVEntry,
        remotePath: String,
        settings: WebDAVScrapeSettings,
        sourceOrder: [ScrapeSource]
    ) async throws -> WebDAVScrapeBatchResult {
        let ext = (entry.displayName as NSString).pathExtension.lowercased()
        guard TagWriterService.writableExtensions.contains(ext) else {
            return WebDAVScrapeBatchResult(
                originalRemotePath: remotePath,
                finalRemotePath: nil,
                status: "skipped",
                reason: ScrapeBatchService.SkipReason.unsupportedFormat,
                writtenFields: [],
                candidateCount: 0
            )
        }

        let localURL: URL
        do {
            localURL = try await download(entry, remotePath)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AppLog.warn(.scrape, "⚠️ [WebDAV 批量刮削] 下载失败 \(remotePath): \(error)")
            return failedResult(remotePath: remotePath, reason: "下载失败: \(message(for: error))")
        }
        if Task.isCancelled { throw CancellationError() }

        let tags = await readMetadata(localURL)
        let query = ScrapeLogic.searchQuery(title: tags.title, fileName: entry.displayName)
        let sources = await ScrapeBatchService.scrapeSources(
            query: query,
            artist: tags.artist ?? "",
            search: search
        )
        if Task.isCancelled { throw CancellationError() }
        let candidates = ScrapeLogic.mergedCandidates(sources: sources, sourceOrder: sourceOrder)
        let decision = ScrapeBatchService.decideWrite(
            libraryMode: false,
            fileExists: true,
            formatSupported: true,
            candidates: candidates,
            fileArtist: tags.artist
        )
        switch decision {
        case .skip(let reason):
            return WebDAVScrapeBatchResult(
                originalRemotePath: remotePath,
                finalRemotePath: nil,
                status: "skipped",
                reason: reason,
                writtenFields: [],
                candidateCount: candidates.count
            )
        case .write(let values):
            return try await writeBatchEntry(
                remotePath: remotePath,
                localURL: localURL,
                values: values,
                settings: settings,
                candidateCount: candidates.count
            )
        }
    }

    private func writeBatchEntry(
        remotePath: String,
        localURL: URL,
        values: ScrapeFieldValues,
        settings: WebDAVScrapeSettings,
        candidateCount: Int
    ) async throws -> WebDAVScrapeBatchResult {
        var request = ScrapeLogic.makeTagWriteRequest(
            values: values,
            renameTemplate: settings.renameTemplate
        )
        var wroteCover = false
        if let coverURL = values.coverURL {
            if let data = await coverLoad(coverURL) {
                request.coverData = data
                wroteCover = true
            } else {
                AppLog.warn(.scrape, "⚠️ [WebDAV 批量刮削] 封面下载失败（跳过封面） \(coverURL.absoluteString)")
            }
        }
        let writeOutcome: WebDAVScrapeTagWriteOutcome
        do {
            writeOutcome = try writeTags(localURL, request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AppLog.warn(.scrape, "⚠️ [WebDAV 批量刮削] 写标签失败 \(remotePath): \(error)")
            return failedResult(
                remotePath: remotePath,
                reason: "写入失败: \(message(for: error))",
                candidateCount: candidateCount
            )
        }
        let renamedName = writeOutcome.renamed ? writeOutcome.finalURL.lastPathComponent : nil
        do {
            let writeBackResult = try await writeBack.writeBack(
                originalRemotePath: remotePath,
                localFileURL: writeOutcome.finalURL,
                renamedFileName: renamedName
            )
            let writtenFields = values.writtenFieldNames(coverWritten: wroteCover)
            AppLog.info(
                .scrape,
                "✅ [WebDAV 批量刮削] \(remotePath) → \(writeBackResult.finalRemotePath) fields=\(writtenFields)"
            )
            return WebDAVScrapeBatchResult(
                originalRemotePath: remotePath,
                finalRemotePath: writeBackResult.finalRemotePath,
                status: "written",
                reason: "",
                writtenFields: writtenFields,
                candidateCount: candidateCount
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AppLog.warn(.scrape, "⚠️ [WebDAV 批量刮削] 写回失败 \(remotePath): \(error)")
            return failedResult(
                remotePath: remotePath,
                reason: "写回失败: \(message(for: error))",
                candidateCount: candidateCount
            )
        }
    }

    private func failedResult(
        remotePath: String,
        reason: String,
        candidateCount: Int = 0
    ) -> WebDAVScrapeBatchResult {
        WebDAVScrapeBatchResult(
            originalRemotePath: remotePath,
            finalRemotePath: nil,
            status: "failed",
            reason: reason,
            writtenFields: [],
            candidateCount: candidateCount
        )
    }

    private func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// TagWriter 写标签结果（Sendable 快照）。
struct WebDAVScrapeTagWriteOutcome: Equatable, Sendable {
    let finalURL: URL
    let renamed: Bool
    let wroteCover: Bool
}

/// 文件当前标签摘要（Sendable 快照）。
struct WebDAVScrapeFileTags: Equatable, Sendable {
    let title: String?
    let artist: String?
}
