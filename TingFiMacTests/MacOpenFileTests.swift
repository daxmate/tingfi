//
//  MacOpenFileTests.swift
//  TingFiMacTests
//
//  T7 文件关联的行为锁定：路径归一化匹配、已在库直接播、不在库先导入再播、
//  重复打开不重复导入（生产源随测试包编译：TingFi/Mac/MacOpenFilePlanner.swift）。
//

import XCTest

@MainActor
final class MacOpenFileTests: XCTestCase {
    private final class Recorder {
        var importedBatches: [[URL]] = []
        var importedCount: Int { importedBatches.count }
        var playedStableIds: [String] = []
        var willImportURLs: [URL] = []
    }

    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSession(
        recorder: Recorder,
        supported: Set<String> = ["mp3", "flac", "ogg", "dsf"],
        pollAttempts: Int = 1,
        lookup: @escaping (String) -> String?
    ) -> MacOpenFileSession {
        MacOpenFileSession(dependencies: .init(
            isSupported: { supported.contains($0.pathExtension.lowercased()) },
            lookupStableId: lookup,
            importFiles: { urls in recorder.importedBatches.append(urls) },
            play: { stableId in recorder.playedStableIds.append(stableId) },
            willImport: { recorder.willImportURLs.append($0) },
            prepare: {},
            indexPollAttempts: pollAttempts,
            indexPollDelayNanoseconds: 0,
            importGraceInterval: 300,
            now: { [fixedNow] in fixedNow }
        ))
    }

    private func audioURL(_ path: String) -> URL {
        URL(fileURLWithPath: path)
    }

    // MARK: - 路径归一化

    func testLookupPathStandardizesDotDotAndTrailingSlash() {
        XCTAssertEqual(
            MacOpenFilePlanner.lookupPath(for: audioURL("/tmp/music/../music/a.mp3")),
            "/tmp/music/a.mp3"
        )
        XCTAssertEqual(
            MacOpenFilePlanner.lookupPath(for: URL(string: "file:///tmp/music/a.mp3")!),
            "/tmp/music/a.mp3"
        )
        XCTAssertNil(MacOpenFilePlanner.lookupPath(for: URL(string: "https://example.com/a.mp3")!))
    }

    func testLookupReceivesNormalizedPath() async {
        let recorder = Recorder()
        var queried: [String] = []
        let session = makeSession(recorder: recorder) { path in
            queried.append(path)
            return nil
        }

        _ = await session.open([audioURL("/tmp/music/../music/a.mp3")])
        // 至少查一次库；导入等待期还会再查一次 —— 每次入参都必须是归一化后的路径。
        XCTAssertFalse(queried.isEmpty)
        XCTAssertEqual(Set(queried), ["/tmp/music/a.mp3"])
    }

    // MARK: - 已在库直接播

    func testPlaysDirectlyWhenAlreadyInLibrary() async {
        let recorder = Recorder()
        let session = makeSession(recorder: recorder) { path in
            path == "/tmp/music/a.mp3" ? "stable-a" : nil
        }

        let outcomes = await session.open([audioURL("/tmp/music/a.mp3")])

        XCTAssertEqual(outcomes, [.playedInLibrary])
        XCTAssertEqual(recorder.playedStableIds, ["stable-a"])
        XCTAssertEqual(recorder.importedCount, 0, "已在库不得走导入（会复制第二份文件）")
        XCTAssertTrue(recorder.willImportURLs.isEmpty)
    }

    // MARK: - 不在库：先导入再播

    func testImportsThenPlaysWhenMissing() async {
        let recorder = Recorder()
        var imported = false
        let session = MacOpenFileSession(dependencies: .init(
            isSupported: { $0.pathExtension.lowercased() == "ogg" },
            lookupStableId: { path in
                guard path == "/tmp/music/b.ogg" else { return nil }
                return imported ? "stable-b" : nil
            },
            importFiles: { urls in
                recorder.importedBatches.append(urls)
                imported = true
            },
            play: { recorder.playedStableIds.append($0) },
            willImport: { recorder.willImportURLs.append($0) },
            prepare: {},
            indexPollAttempts: 3,
            indexPollDelayNanoseconds: 0,
            importGraceInterval: 300,
            now: { [fixedNow] in fixedNow }
        ))

        let outcomes = await session.open([audioURL("/tmp/music/b.ogg")])

        XCTAssertEqual(outcomes, [.importedAndPlayed])
        XCTAssertEqual(recorder.importedCount, 1)
        XCTAssertEqual(recorder.importedBatches.first?.map(\.path), ["/tmp/music/b.ogg"])
        XCTAssertEqual(recorder.willImportURLs.map(\.path), ["/tmp/music/b.ogg"], "导入期必须发可见提示")
        XCTAssertEqual(recorder.playedStableIds, ["stable-b"])
    }

    func testImportedButNotIndexedDoesNotPlay() async {
        let recorder = Recorder()
        let session = makeSession(recorder: recorder) { _ in nil }

        let outcomes = await session.open([audioURL("/tmp/music/c.dsf")])

        XCTAssertEqual(outcomes, [.importedButNotIndexed])
        XCTAssertEqual(recorder.importedCount, 1)
        XCTAssertTrue(recorder.playedStableIds.isEmpty)
    }

    // MARK: - 重复打开不重复导入

    func testRepeatedOpenAfterResolvedPlaysWithoutImport() async {
        let recorder = Recorder()
        var imported = false
        let session = MacOpenFileSession(dependencies: .init(
            isSupported: { $0.pathExtension.lowercased() == "mp3" },
            lookupStableId: { _ in imported ? "stable-d" : nil },
            importFiles: { urls in
                recorder.importedBatches.append(urls)
                imported = true
            },
            play: { recorder.playedStableIds.append($0) },
            willImport: { recorder.willImportURLs.append($0) },
            prepare: {},
            indexPollAttempts: 3,
            indexPollDelayNanoseconds: 0,
            importGraceInterval: 300,
            now: { [fixedNow] in fixedNow }
        ))

        let first = await session.open([audioURL("/tmp/music/d.mp3")])
        let second = await session.open([audioURL("/tmp/music/d.mp3")])

        XCTAssertEqual(first, [.importedAndPlayed])
        XCTAssertEqual(second, [.playedInLibrary])
        XCTAssertEqual(recorder.importedCount, 1, "第二次打开不得再导入/复制")
        XCTAssertEqual(recorder.playedStableIds, ["stable-d", "stable-d"])
    }

    func testRepeatedOpenBeforeIndexSkipsSecondImport() async {
        let recorder = Recorder()
        let session = makeSession(recorder: recorder) { _ in nil }

        _ = await session.open([audioURL("/tmp/music/e.ogg")])
        let second = await session.open([audioURL("/tmp/music/e.ogg")])

        XCTAssertEqual(second, [.importedButNotIndexed])
        XCTAssertEqual(recorder.importedCount, 1, "索引未收录 + 宽限期内不得重复导入")
    }

    func testSameFileTwiceInOneBatchImportsOnce() async {
        let recorder = Recorder()
        let session = makeSession(recorder: recorder) { _ in nil }
        let url = audioURL("/tmp/music/f.ogg")

        let outcomes = await session.open([url, url])

        XCTAssertEqual(recorder.importedCount, 1)
        XCTAssertEqual(outcomes.count, 2)
    }

    // MARK: - 拒绝

    func testRejectsUnsupportedFormatAndNonFileURL() async {
        let recorder = Recorder()
        let session = makeSession(recorder: recorder) { _ in nil }

        let unsupported = await session.open([audioURL("/tmp/music/note.txt")])
        let nonFile = await session.open([URL(string: "https://example.com/a.mp3")!])

        XCTAssertEqual(unsupported, [.rejected(.unsupportedFormat)])
        XCTAssertEqual(nonFile, [.rejected(.notFileURL)])
        XCTAssertEqual(recorder.importedCount, 0)
    }
}
