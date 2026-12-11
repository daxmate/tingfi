//
//  ScrapeBatchServiceCoverageTests.swift
//  TingFiTests
//
//  ScrapeBatchService.runBatch / 三源取数（2026-12-07 补覆盖率，第二轮）。
//  已由 ScrapeBatchServiceTests 覆盖的 decideWrite / makeBatchWriteRequest 不再重复，
//  这里只测编排层行为：
//   1. 开关关闭 / 目标为空 → 明确错误；
//   2. paths 与 library 两种目标集 + 单文件三态（skipped 三种原因 / written / failed）；
//   3. 单批 100 首上限（truncated）与进度回调顺序；
//   4. 取消传播：绝不把取消写成 skipped；
//   5. 三源并发取数（scrapeSources）与流式回调（scrapeSourcesStreaming）。
//
//  全部注入假检索 + 假 sleep：不发真实网络；文件用临时目录里的真实小 fixture。
//

import Foundation
import os
import Testing

@testable import TingFi

// MARK: - 夹具

/// 进度回调是 `@MainActor @Sendable`，用锁保护的同步收集器：写入顺序 = 到达顺序。
/// 不要用 actor + 游离 Task 收集——到达时机不确定，顺序断言会 flake。
private final class BatchResultRecorder: Sendable {
    private let items = OSAllocatedUnfairLock<[ScrapeBatchResult]>(initialState: [])

    func append(_ result: ScrapeBatchResult) {
        items.withLock { $0.append(result) }
    }

    func all() -> [ScrapeBatchResult] {
        items.withLock { $0 }
    }
}

/// 同步回调（ScrapeSourceCallback 非 async）用锁保护即可；
/// 不要用 actor + Task 写，固定 sleep 等待在 CI 慢机上必 flake。
private final class SourceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [(ScrapeSource, [ScrapeCandidate])] = []

    func append(_ source: ScrapeSource, _ candidates: [ScrapeCandidate]) {
        lock.lock()
        defer { lock.unlock() }
        seen.append((source, candidates))
    }

    func all() -> [(ScrapeSource, [ScrapeCandidate])] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }
}

private enum BatchFixture {
    /// 任何源、任何 query 都返回同一组候选（编排层测试不关心源差异）。
    static func constant(_ candidates: [ScrapeCandidate]) -> ScrapeBatchService.ScrapeSourceSearch {
        { _, _, _ in candidates }
    }

    static func candidate(
        id: String = "c1",
        title: String? = "Scraped Title",
        artist: String? = "Scraped Artist",
        album: String? = "Scraped Album",
        year: Int? = 1999,
        genre: String? = "Rock"
    ) -> ScrapeCandidate {
        ScrapeCandidate(
            source: ScrapeSource.musicbrainz.rawValue,
            id: id,
            title: title,
            artist: artist,
            album: album,
            coverURL: nil,
            year: year,
            genre: genre,
            track: 2,
            albumArtist: "Album Artist",
            durationMs: 200_000
        )
    }

    static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScrapeBatchCoverage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func writeFile(
        in directory: URL,
        named name: String,
        contents: String = "not audio"
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    static func makeMP3(in directory: URL, named name: String) throws -> URL {
        let url = directory.appendingPathComponent("\(name).mp3")
        try Data(base64Encoded: TestAudioFixtures.mp3Empty)?.write(to: url)
        return url
    }

    /// 生产默认 sleep 是 0.8s/首：批量用例注入这个空实现，保持「逐首间隔」分支仍被走到。
    static let immediateSleep: @Sendable (TimeInterval) async throws -> Void = { _ in }

    static let defaultSettings = DeleteSettings()
}

// MARK: - 前置拒绝

@Suite("批量刮削：前置拒绝", .serialized)
struct ScrapeBatchPreconditionTests {
    @Test("batchEnabled=false → throw disabled（不进目标集解析）")
    func disabledBatchThrows() async {
        var thrown: Error?
        do {
            _ = try await ScrapeBatchService.runBatch(
                paths: ["/tmp/whatever.flac"],
                libraryMode: false,
                batchEnabled: false,
                progress: { _ in },
                search: BatchFixture.constant([]),
                settings: BatchFixture.defaultSettings,
                sleep: BatchFixture.immediateSleep
            )
        } catch {
            thrown = error
        }
        guard let thrown else {
            Issue.record("batchEnabled=false 必须抛错")
            return
        }
        guard case ScrapeBatchError.disabled = thrown else {
            Issue.record("期望 .disabled，实际 \(thrown)")
            return
        }
    }

    @Test("paths 模式全空 / 全空白 → throw emptyTarget")
    func emptyPathsThrowEmptyTarget() async {
        var thrown: Error?
        do {
            _ = try await ScrapeBatchService.runBatch(
                paths: ["", "   ", "\n"],
                libraryMode: false,
                batchEnabled: true,
                progress: { _ in },
                search: BatchFixture.constant([]),
                settings: BatchFixture.defaultSettings,
                sleep: BatchFixture.immediateSleep
            )
        } catch {
            thrown = error
        }
        guard let thrown else {
            Issue.record("全空白目标必须抛错")
            return
        }
        guard case ScrapeBatchError.emptyTarget = thrown else {
            Issue.record("期望 .emptyTarget，实际 \(thrown)")
            return
        }
    }
}

// MARK: - 单文件三态

@Suite("批量刮削：单文件三态", .serialized)
struct ScrapeBatchFileOutcomeTests {
    @Test("文件不存在 / 格式不支持 / 无候选 → 三种 skipped 原因，且保持目标顺序")
    func skippedReasonsAndOrder() async throws {
        let directory = try BatchFixture.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let missing = directory.appendingPathComponent("missing.flac").path
        let unsupported = try BatchFixture.writeFile(in: directory, named: "notes.txt").path
        let noCandidate = try BatchFixture.makeMP3(in: directory, named: "silent").path

        let recorder = BatchResultRecorder()
        let (results, truncated) = try await ScrapeBatchService.runBatch(
            paths: [missing, unsupported, noCandidate],
            libraryMode: false,
            batchEnabled: true,
            progress: { result in recorder.append(result) },
            search: BatchFixture.constant([]),
            settings: BatchFixture.defaultSettings,
            sleep: BatchFixture.immediateSleep
        )

        #expect(!truncated)
        #expect(results.map(\.path) == [missing, unsupported, noCandidate])
        #expect(results.map(\.status) == ["skipped", "skipped", "skipped"])
        #expect(results.map(\.reason) == [
            ScrapeBatchService.SkipReason.fileMissing,
            ScrapeBatchService.SkipReason.unsupportedFormat,
            ScrapeBatchService.SkipReason.noCandidates,
        ])
        // 进度回调与结果同序（同步写入，runBatch 返回时已全部到达）
        let reported = recorder.all()
        #expect(reported.map(\.path) == results.map(\.path))
    }

    @Test("有候选 → 真实写入标签：status=written，writtenFields 反映候选字段")
    func writesTagsToRealFile() async throws {
        let directory = try BatchFixture.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try BatchFixture.makeMP3(in: directory, named: "writable")

        let candidate = BatchFixture.candidate()
        let (results, truncated) = try await ScrapeBatchService.runBatch(
            paths: [url.path],
            libraryMode: false,
            batchEnabled: true,
            progress: { _ in },
            search: BatchFixture.constant([candidate]),
            settings: BatchFixture.defaultSettings,
            sleep: BatchFixture.immediateSleep
        )

        #expect(!truncated)
        #expect(results.count == 1)
        let result = results[0]
        #expect(result.status == "written")
        #expect(result.reason.isEmpty)
        // 三源都返回同一候选 → 合并后 candidateCount = 源数
        #expect(result.candidateCount == ScrapeSource.allCases.count)
        #expect(result.writtenFields.contains("title"))
        #expect(result.writtenFields.contains("artist"))
        #expect(result.writtenFields.contains("album"))
    }

    @Test("写标签失败 → status=failed 且带「写入失败:」原因，不中断整批")
    func writeFailureIsPerFile() async throws {
        let directory = try BatchFixture.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 目录名叫 x.mp3：存在 + 扩展名可写，但 SFB 打不开 → 写入抛错
        let blocked = directory.appendingPathComponent("blocked.mp3")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)

        let (results, _) = try await ScrapeBatchService.runBatch(
            paths: [blocked.path],
            libraryMode: false,
            batchEnabled: true,
            progress: { _ in },
            search: BatchFixture.constant([BatchFixture.candidate()]),
            settings: BatchFixture.defaultSettings,
            sleep: BatchFixture.immediateSleep
        )

        #expect(results.count == 1)
        #expect(results[0].status == "failed")
        #expect(results[0].reason.hasPrefix("写入失败:"))
        #expect(results[0].writtenFields.isEmpty)
    }

    @Test("library 模式目标集来自注入查询（year/genre 缺失曲目），不在 paths 里的文件不处理")
    func libraryModeUsesInjectedTargets() async throws {
        let directory = try BatchFixture.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = try BatchFixture.makeMP3(in: directory, named: "library-target")

        let (results, truncated) = try await ScrapeBatchService.runBatch(
            paths: ["/tmp/ignored.flac"],
            libraryMode: true,
            batchEnabled: true,
            progress: { _ in },
            search: BatchFixture.constant([BatchFixture.candidate()]),
            settings: BatchFixture.defaultSettings,
            libraryPaths: { [target.path] },
            sleep: BatchFixture.immediateSleep
        )

        #expect(!truncated)
        #expect(results.map(\.path) == [target.path])
        #expect(results[0].status == "written")
    }
}

// MARK: - 上限 / 取消

@Suite("批量刮削：上限与取消", .serialized)
struct ScrapeBatchLimitTests {
    @Test("目标 > 100 → 只处理前 100 首并 truncated=true")
    func truncatesAtBatchLimit() async throws {
        let paths = (0 ..< 101).map { "/nonexistent/scrub-\($0).flac" }

        let (results, truncated) = try await ScrapeBatchService.runBatch(
            paths: paths,
            libraryMode: false,
            batchEnabled: true,
            progress: { _ in },
            search: BatchFixture.constant([]),
            settings: BatchFixture.defaultSettings,
            sleep: BatchFixture.immediateSleep
        )

        #expect(truncated)
        #expect(results.count == ScrapeLogic.batchLimit)
        #expect(results.map(\.path) == Array(paths.prefix(ScrapeLogic.batchLimit)))
        #expect(results.allSatisfy { $0.status == "skipped" })
    }

    @Test("取消发生在单文件处理中 → 抛 CancellationError，绝不写成 skipped")
    func cancellationPropagates() async throws {
        let directory = try BatchFixture.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try BatchFixture.makeMP3(in: directory, named: "cancel-me")

        // 源查询内部吞错（含取消）→ 只有 runBatch 每文件后的检查点能把取消传播出去。
        let hangingSearch: ScrapeBatchService.ScrapeSourceSearch = { _, _, _ in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return []
        }
        let task = Task {
            try await ScrapeBatchService.runBatch(
                paths: [url.path],
                libraryMode: false,
                batchEnabled: true,
                progress: { _ in },
                search: hangingSearch,
                settings: BatchFixture.defaultSettings,
                sleep: BatchFixture.immediateSleep
            )
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()

        let outcome = await task.result
        switch outcome {
        case .success(let value):
            Issue.record("取消后不得成功返回：\(value.results.map(\.status))")
        case .failure(let error):
            #expect(error is CancellationError)
        }
    }
}

// MARK: - 三源取数

@Suite("批量刮削：三源取数")
struct ScrapeBatchSourceTests {
    @Test("scrapeSources 并发取全部源：结果按源归组，缺源也给空数组占位")
    func scrapeSourcesGroupsBySource() async {
        let search: ScrapeBatchService.ScrapeSourceSearch = { source, query, artist in
            #expect(!query.isEmpty)
            #expect(artist == "Artist")
            return [BatchFixture.candidate(id: source.rawValue)]
        }

        let sources = await ScrapeBatchService.scrapeSources(query: "Query", artist: "Artist", search: search)

        #expect(Set(sources.keys) == Set(ScrapeSource.allCases))
        for source in ScrapeSource.allCases {
            #expect(sources[source]?.map(\.id) == [source.rawValue])
        }
    }

    @Test("scrapeSourcesStreaming：每个源完成即回调一次（不攒批），源集合完整")
    func streamingDeliversEachSourceOnce() async {
        let recorder = SourceRecorder()
        let search: ScrapeBatchService.ScrapeSourceSearch = { source, _, _ in
            [BatchFixture.candidate(id: "stream-\(source.rawValue)")]
        }

        await ScrapeBatchService.scrapeSourcesStreaming(
            query: "Query",
            artist: "Artist",
            search: search,
            onSource: { source, candidates in
                recorder.append(source, candidates)
            }
        )

        let seen = recorder.all()
        #expect(seen.count == ScrapeSource.allCases.count)
        #expect(Set(seen.map { $0.0 }) == Set(ScrapeSource.allCases))
        for (source, candidates) in seen {
            #expect(candidates.map(\.id) == ["stream-\(source.rawValue)"])
        }
    }
}
