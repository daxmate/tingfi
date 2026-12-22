//
//  WebDAVScrapeServiceTests.swift
//  TingFiTests
//
//  网络曲库 · 刮削写回服务防回归（2026-12-22）：
//  查询构造 / 单曲写回（模板改名 + 字段 + 封面）/ 批量聚合（written/skipped/failed）/ 取消传播。
//

import Foundation
import os
import Testing

@testable import TingFi

struct WebDAVScrapeServiceTests: Sendable {
    private let baseURL = URL(string: "https://nas.local:5006/dav/")!

    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("webdav-scrape-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeEntry(_ name: String, isDirectory: Bool = false) -> WebDAVEntry {
        WebDAVEntry(
            href: "/dav/music/\(name)",
            displayName: name,
            isDirectory: isDirectory,
            contentLength: 1024,
            lastModified: nil,
            contentType: nil
        )
    }

    private func makeCandidate(source: ScrapeSource, title: String = "Scraped Title") -> ScrapeCandidate {
        ScrapeCandidate(
            source: source.rawValue,
            id: nil,
            title: title,
            artist: "Scraped Artist",
            album: "Scraped Album",
            coverURL: URL(string: "https://cover.example.com/a.jpg"),
            year: 2020,
            genre: "Pop",
            track: 1,
            albumArtist: nil,
            durationMs: nil
        )
    }

    private var defaultSettings: WebDAVScrapeSettings {
        WebDAVScrapeSettings(renameTemplate: "{artist} - {title}", sourceOrder: ["itunes"])
    }

    // MARK: - 查询构造 / 候选源顺序

    @Test("searchCandidates：有 title 用 title；title 为空回落文件名 stem；源顺序按 settings resolvedOrder")
    func searchCandidatesBuildsQueryAndOrder() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let channel = WebDAVMockWriteChannel()
        let downloadRoot = root.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadRoot, withIntermediateDirectories: true)
        let searchQueries = OSAllocatedUnfairLock<[(ScrapeSource, String, String)]>(initialState: [])
        let search: ScrapeBatchService.ScrapeSourceSearch = { source, query, artist in
            searchQueries.withLock { $0.append((source, query, artist)) }
            return [self.makeCandidate(source: source)]
        }
        let service = WebDAVScrapeService(
            baseURL: baseURL,
            writeBack: WebDAVWriteBackService(channel: channel, cache: cache, baseURL: baseURL),
            download: { _, remotePath in
                let file = downloadRoot.appendingPathComponent(remotePath.replacingOccurrences(of: "/", with: "_"))
                if !FileManager.default.fileExists(atPath: file.path) {
                    try Data("audio".utf8).write(to: file)
                }
                return file
            },
            search: search,
            readMetadata: { url in
                if url.lastPathComponent.contains("notitle") {
                    return WebDAVScrapeFileTags(title: nil, artist: nil)
                }
                return WebDAVScrapeFileTags(title: "File Title", artist: "File Artist")
            },
            readSettings: { self.defaultSettings }
        )

        let withTitle = try await service.searchCandidates(
            entry: makeEntry("x.mp3"),
            remotePath: "music/x.mp3"
        )
        #expect(withTitle.query == "File Title")
        #expect(withTitle.sourceOrder == [.itunes, .netease, .musicbrainz])
        #expect(Set(withTitle.candidatesBySource.keys) == Set(ScrapeSource.allCases))
        #expect(withTitle.orderedCandidates.first?.source == ScrapeSource.itunes.rawValue)

        let noTitle = try await service.searchCandidates(
            entry: makeEntry("notitle song.mp3"),
            remotePath: "music/notitle song.mp3"
        )
        #expect(noTitle.query == "notitle song")

        let recorded = searchQueries.withLock { $0 }
        // 每次搜索 3 源（allCases 并发查询），共 6 次；artist 透传文件 artist
        #expect(recorded.count == 6)
        #expect(recorded.filter { $0.1 == "File Title" }.count == 3)
        #expect(recorded.filter { $0.1 == "notitle song" }.count == 3)
        #expect(recorded.allSatisfy { $0.2 == "File Artist" || $0.2.isEmpty })
    }

    // MARK: - 单曲写回

    @Test("writeSelectedCandidate：字段映射 / 封面 / 模板改名 / 最终远端名来自 finalURL.lastPathComponent")
    func writeSelectedCandidateUsesTemplateAndCover() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let channel = WebDAVMockWriteChannel()
        let localFile = root.appendingPathComponent("music_a.mp3")
        try Data("old".utf8).write(to: localFile)
        let capturedRequests = OSAllocatedUnfairLock<[TagWriteRequest]>(initialState: [])
        let service = WebDAVScrapeService(
            baseURL: baseURL,
            writeBack: WebDAVWriteBackService(channel: channel, cache: cache, baseURL: baseURL, makeToken: { "tok" }),
            download: { _, _ in localFile },
            search: { source, _, _ in [self.makeCandidate(source: source)] },
            coverLoad: { _ in Data([0xFF, 0xD8, 0xFF, 0xD9]) },
            writeTags: { url, request in
                capturedRequests.withLock { $0.append(request) }
                let newName = "\(request.artist ?? "Unknown") - \(request.title ?? "Unknown").mp3"
                let newURL = url.deletingLastPathComponent().appendingPathComponent(newName)
                try? FileManager.default.removeItem(at: newURL)
                try FileManager.default.moveItem(at: url, to: newURL)
                return WebDAVScrapeTagWriteOutcome(
                    finalURL: newURL,
                    renamed: true,
                    wroteCover: request.coverData != nil
                )
            },
            readMetadata: { _ in WebDAVScrapeFileTags(title: "File Title", artist: "File Artist") },
            readSettings: { self.defaultSettings }
        )
        let candidate = makeCandidate(source: .netease)
        let searchResult = WebDAVScrapeSearchResult(
            remotePath: "music/a.mp3",
            localURL: localFile,
            query: "File Title",
            sourceOrder: [.netease],
            candidatesBySource: [.netease: [candidate]]
        )

        let result = try await service.writeSelectedCandidate(candidate, searchResult: searchResult)

        #expect(result.originalRemotePath == "music/a.mp3")
        #expect(result.finalRemotePath == "music/Scraped Artist - Scraped Title.mp3")
        #expect(result.renamed == true)
        #expect(result.writtenFields.contains("title"))
        #expect(result.writtenFields.contains("cover"))
        let requests = capturedRequests.withLock { $0 }
        let request = try #require(requests.first)
        #expect(request.title == "Scraped Title")
        #expect(request.artist == "Scraped Artist")
        #expect(request.album == "Scraped Album")
        #expect(request.year == 2020)
        #expect(request.genre == "Pop")
        #expect(request.trackNumber == 1)
        #expect(request.renameTemplate == "{artist} - {title}")
        #expect(request.coverData != nil)
        let calls = await channel.recordedCalls()
        #expect(calls.map(\.method) == [.put, .move, .delete])
        #expect(calls.contains { $0.method == .move && $0.targetPath == "music/Scraped Artist - Scraped Title.mp3" && $0.overwrite == false })
        let oldRel = WebDAVCacheLayout.relativePath(baseURL: baseURL, remotePath: "music/a.mp3")
        let newRel = WebDAVCacheLayout.relativePath(
            baseURL: baseURL,
            remotePath: "music/Scraped Artist - Scraped Title.mp3"
        )
        #expect(await cache.record(for: oldRel) == nil)
        #expect(await cache.record(for: newRel) != nil)
    }

    // MARK: - 批量

    @Test("batch：当前目录音频顺序处理（不递归），聚合 written/skipped/failed，单文件失败不中断，进度 done/total")
    func batchAggregatesResultsAndContinues() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let channel = WebDAVMockWriteChannel()
        let downloadRoot = root.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadRoot, withIntermediateDirectories: true)
        let progressLog = OSAllocatedUnfairLock<[WebDAVScrapeBatchProgress]>(initialState: [])
        // BadWrite 拿到候选后再在写标签阶段失败：metadata 给 query，search 只对 NoHit 返回空
        let searchWithBad: ScrapeBatchService.ScrapeSourceSearch = { source, query, _ in
            if query == "NoHit" { return [] }
            return [self.makeCandidate(source: source)]
        }
        let service = WebDAVScrapeService(
            baseURL: baseURL,
            writeBack: WebDAVWriteBackService(channel: channel, cache: cache, baseURL: baseURL, makeToken: { "tok" }),
            download: { _, remotePath in
                if remotePath.contains("dlfail") { throw WebDAVDownloadError.timeout }
                let file = downloadRoot.appendingPathComponent(remotePath.replacingOccurrences(of: "/", with: "_"))
                if !FileManager.default.fileExists(atPath: file.path) {
                    try Data("audio".utf8).write(to: file)
                }
                return file
            },
            search: searchWithBad,
            coverLoad: { _ in nil },
            writeTags: { url, request in
                if url.lastPathComponent.contains("bad") {
                    throw TagWriterError.writeFailed("boom")
                }
                return WebDAVScrapeTagWriteOutcome(finalURL: url, renamed: false, wroteCover: request.coverData != nil)
            },
            readMetadata: { url in
                let name = url.lastPathComponent
                if name.contains("nohit") { return WebDAVScrapeFileTags(title: "NoHit", artist: "A") }
                if name.contains("bad") { return WebDAVScrapeFileTags(title: "BadWrite", artist: "A") }
                return WebDAVScrapeFileTags(title: "Good", artist: "A")
            },
            readSettings: { self.defaultSettings },
            sleep: { _ in }
        )
        let entries = [
            makeEntry("a.mp3"),
            makeEntry("b.wav"),
            makeEntry("nohit.mp3"),
            makeEntry("bad.mp3"),
            makeEntry("dlfail.mp3"),
            makeEntry("folder.mp3", isDirectory: true),
        ]

        let results = try await service.runBatch(
            entries: entries,
            currentPath: "music",
            batchEnabled: true
        ) { progress in
            progressLog.withLock { $0.append(progress) }
        }

        #expect(results.count == 5)
        #expect(results.map(\.status) == ["written", "skipped", "skipped", "failed", "failed"])
        #expect(results.map { $0.originalRemotePath } == [
            "music/a.mp3",
            "music/b.wav",
            "music/nohit.mp3",
            "music/bad.mp3",
            "music/dlfail.mp3",
        ])
        #expect(results[0].finalRemotePath == "music/a.mp3")
        #expect(results[1].reason == ScrapeBatchService.SkipReason.unsupportedFormat)
        #expect(results[2].reason == ScrapeBatchService.SkipReason.noCandidates)
        let progress = progressLog.withLock { $0 }
        #expect(progress.last == WebDAVScrapeBatchProgress(done: 5, total: 5, currentFileName: "dlfail.mp3"))
    }

    @Test("batch：batchEnabled=false → 抛 ScrapeBatchError.disabled，不发任何下载/搜索")
    func batchDisabledRejects() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let channel = WebDAVMockWriteChannel()
        let downloadCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let service = WebDAVScrapeService(
            baseURL: baseURL,
            writeBack: WebDAVWriteBackService(channel: channel, cache: cache, baseURL: baseURL),
            download: { _, _ in
                downloadCount.withLock { $0 += 1 }
                return root.appendingPathComponent("x.mp3")
            },
            search: { _, _, _ in [] },
            readSettings: { self.defaultSettings }
        )
        await #expect(throws: ScrapeBatchError.disabled) {
            _ = try await service.runBatch(
                entries: [makeEntry("a.mp3")],
                currentPath: "music",
                batchEnabled: false
            ) { _ in }
        }
        #expect(downloadCount.withLock { $0 } == 0)
    }

    @Test("batch：取消传播 CancellationError（不把取消当 failed/skipped）")
    func batchPropagatesCancellation() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = WebDAVCacheStore(rootURL: root)
        let channel = WebDAVMockWriteChannel()
        let downloadRoot = root.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadRoot, withIntermediateDirectories: true)
        let service = WebDAVScrapeService(
            baseURL: baseURL,
            writeBack: WebDAVWriteBackService(channel: channel, cache: cache, baseURL: baseURL),
            download: { _, remotePath in
                if remotePath.contains("cancel") { throw CancellationError() }
                let file = downloadRoot.appendingPathComponent(remotePath.replacingOccurrences(of: "/", with: "_"))
                try Data("audio".utf8).write(to: file)
                return file
            },
            search: { source, _, _ in [self.makeCandidate(source: source)] },
            coverLoad: { _ in nil },
            writeTags: { url, request in
                WebDAVScrapeTagWriteOutcome(finalURL: url, renamed: false, wroteCover: request.coverData != nil)
            },
            readMetadata: { _ in WebDAVScrapeFileTags(title: "Good", artist: "A") },
            readSettings: { self.defaultSettings },
            sleep: { _ in }
        )
        do {
            _ = try await service.runBatch(
                entries: [makeEntry("a.mp3"), makeEntry("cancel.mp3")],
                currentPath: "music",
                batchEnabled: true
            ) { _ in }
            Issue.record("取消应抛出 CancellationError")
        } catch {
            #expect(error is CancellationError)
        }
    }
}
