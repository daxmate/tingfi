//
//  SyncManualLyricsTests.swift
//  TingFiTests
//
//  T4（批 2C，2026-12-11）**自制歌词纳入局域网同步**的守护用例。
//
//  契约：`docs/sync-contract.md` §2 F3；不变量 INV-21（身份键 = 歌曲 content_hash）/
//  INV-22（定位不到不写孤儿、必须记账）。
//
//  覆盖（每条都对应一个可回归的判据）：
//  1. 命名空间：`@manual-lyrics/{content_hash}.json` 的构造/解析/拒绝形态；
//     与 F2 `@lyrics/` **互不串味**（aligned 的 `isLyricsPath` 不认自制路径）。
//  2. 身份映射链路：本端 stableId → 歌曲 content_hash → 对端 stableId（两侧 stableId 不同）。
//  3. 无此歌 → 丢弃且不落盘（INV-22）。
//  4. 冲突：保留最新；同时间戳保留本端。
//  5. 容量上限：> 512KB 不编码、收到也不落盘（计入丢弃）。
//  6. 载荷摘要校验失败 → 拒绝落盘（`.failed`）。
//  7. 投影（outbox）：孤儿清理、确定性编码（同字节同 mtime ⇒ 同信封）。
//  8. 补发计划：aligned 内容不同**不推**（F2 只补不覆盖）；自制内容不同**推**（F3 保留最新）。
//  9. 披露投影：自制歌词三行（已接收 / 丢弃 / 保留本端）。
//

import Foundation

import Testing

@testable import TingFi

@Suite("T4 自制歌词同步：命名空间 / 身份 / 冲突 / 容量 / 披露")
struct SyncManualLyricsTests {
    // MARK: - 夹具

    private func tempDir(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tingfi-manual-lyrics-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 歌词文件字节（与真实存储同形：`Lyrics` 的 JSON）。
    private func lyricsBytes(_ text: String) throws -> Data {
        let lyrics = Lyrics(
            plainLyrics: text,
            syncedLyrics: [LyricsLine(timestamp: 1.0, text: text)],
            isInstrumental: false,
            source: .lrclib
        )
        // **必须确定性编码**：本套件多处用「落盘字节 == 新编码字节」判等（验证安装逐字节保真），
        // 而 JSONEncoder 的对象键序在进程早期并不稳定 —— 同一个值两次编码可得不同字节
        // （实测：Debug 下前几次调用会换序，settle 后稳定）。seed 与断言是两次独立编码，
        // 一旦键序不同就假红（2026-12-11 CI：conflictKeepsNewestAndTiesGoLocal 两轮均红，
        // 但落盘内容与 mtime 经取证均正确）。.sortedKeys 与生产
        // `SyncManualLyricsPayload.encode` 同口径，不放宽任何断言。
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(lyrics)
    }

    /// 测试 seam：内存查表（生产只允许 `SyncLyricsContentMapping(identity:)`）。
    private func mapping(
        contentHashByStableId: [String: String],
        stableIdByContentHash: [String: String]
    ) -> SyncLyricsContentMapping {
        SyncLyricsContentMapping(
            contentHashForStableId: { contentHashByStableId[$0] },
            stableIdForContentHash: { stableIdByContentHash[$0] }
        )
    }

    private func store(in directory: URL) -> ManualLyricsStore {
        ManualLyricsStore(directoryProvider: { directory })
    }

    /// 建一个「本端」歌词库：写入一个自制歌词并设定更新时间（模拟用户保存）。
    @discardableResult
    private func seedLocalLyrics(
        _ text: String,
        stableId: String,
        store: ManualLyricsStore,
        updatedAtMs: Int64
    ) throws -> Data {
        let bytes = try lyricsBytes(text)
        try store.install(bytes, forStableId: stableId, updatedAtMs: updatedAtMs)
        return bytes
    }

    /// 生成一个「对端发来」的信封临时文件（模拟文件帧落地）。
    private func makeEnvelopeFile(
        in directory: URL,
        lyricsBytes: Data,
        updatedAtMs: Int64
    ) throws -> URL {
        let envelope = try SyncManualLyricsPayload.encode(lyricsBytes: lyricsBytes, updatedAtMs: updatedAtMs)
        let url = directory.appendingPathComponent("incoming-\(UUID().uuidString).json")
        try envelope.write(to: url)
        return url
    }

    // MARK: - 0. 夹具确定性

    /// 守护：夹具必须确定性编码（键序固定）。
    /// 否则「落盘字节 == 新编码字节」这类断言会随机假红（2026-12-11 事故）。
    @Test("夹具：歌词字节确定性编码（键序固定）")
    func lyricsFixtureEncodingIsDeterministic() throws {
        let bytes = try lyricsBytes("确定性")
        let text = try #require(String(bytes: bytes, encoding: .utf8))
        let keyOrder = ["isInstrumental", "plainLyrics", "source", "syncedLyrics"]
        let positions = keyOrder.compactMap { text.range(of: "\"\($0)\":")?.lowerBound }
        #expect(positions.count == keyOrder.count, "四个键都必须出现")
        #expect(positions == positions.sorted(), "键序必须按 .sortedKeys 升序")
    }

    // MARK: - 1. 命名空间

    @Test("命名空间：@manual-lyrics/{content_hash}.json（与 @lyrics/ 互不串味）")
    func namespaceIsSeparateAndStrict() {
        let hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        #expect(SyncManualLyricsNamespace.wirePath(songContentHash: hash) == "@manual-lyrics/\(hash).json")
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "@manual-lyrics/\(hash).json") == hash)
        // `./` 前缀按规范化处理
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "./@manual-lyrics/\(hash).json") == hash)

        // 非法形态：嵌套 / 扩展名不符 / 空 hash / 路径穿越 / 别家命名空间
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "@manual-lyrics/a/b.json") == nil)
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "@manual-lyrics/\(hash).lrc") == nil)
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "@manual-lyrics/.json") == nil)
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "@manual-lyrics/../\(hash).json") == nil)
        #expect(SyncManualLyricsNamespace.songContentHash(fromWirePath: "@lyrics/\(hash).json") == nil)
        #expect(SyncManualLyricsNamespace.wirePath(songContentHash: "../etc/passwd") == nil)

        // **F2 语义不串味**：aligned 的判定只认 `@lyrics/`
        #expect(SyncLyricsNamespace.isLyricsPath("@manual-lyrics/\(hash).json") == false)
        #expect(SyncManualLyricsNamespace.isManualLyricsPath("@lyrics/\(hash).json") == false)
        // 合并判定（分发 / 内容身份排除用）两类都认
        #expect(SyncLyricsNamespace.isAnyLyricsPath("@lyrics/\(hash).json"))
        #expect(SyncLyricsNamespace.isAnyLyricsPath("@manual-lyrics/\(hash).json"))
        #expect(SyncLyricsNamespace.isAnyLyricsPath("Album/song.flac") == false)
    }

    // MARK: - 2. 身份映射链路 + 投影

    @Test("身份映射：本端 stableId → content_hash → 对端 stableId（本端 stableId 不上线）")
    func identityMappingUsesSongContentHash() throws {
        let localDir = try tempDir("local")
        let outboxDir = try tempDir("outbox")
        let localStore = store(in: localDir)
        let songHash = "aaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999"
        let bytes = try seedLocalLyrics(
            "本端手写", stableId: "local-stable-id",
            store: localStore, updatedAtMs: 1_700_000_000_000
        )

        let localMapping = mapping(
            contentHashByStableId: ["local-stable-id": songHash],
            stableIdByContentHash: [songHash: "local-stable-id"]
        )
        let outbox = SyncManualLyricsOutbox(
            store: localStore, mapping: localMapping, directory: outboxDir
        )
        let entries = SyncManualLyricsManifest.entries(outbox: outbox)
        #expect(entries.count == 1)
        #expect(entries[0].relativePath == "@manual-lyrics/\(songHash).json")
        #expect(entries[0].relativePath.contains("local-stable-id") == false, "本端 stableId 永不上线（INV-21）")
        #expect(entries[0].contentHash == (try? SyncFileChecksum.sha256Hex(
            ofFile: outboxDir.appendingPathComponent("\(songHash).json")
        )))

        // 对端：同 content_hash → 自己的 stableId（两端 stableId 必不同）
        let peerDir = try tempDir("peer")
        let peerStore = store(in: peerDir)
        let peerMapping = mapping(
            contentHashByStableId: [:],
            stableIdByContentHash: [songHash: "peer-stable-id"]
        )
        let receiver = SyncManualLyricsReceiver(store: peerStore, mapping: peerMapping)
        let envelope = try SyncManualLyricsPayload.encode(lyricsBytes: bytes, updatedAtMs: 1_700_000_000_000)
        let incoming = try tempDir("incoming").appendingPathComponent("in.json")
        try envelope.write(to: incoming)

        let outcome = receiver.receive(tempURL: incoming, wirePath: "@manual-lyrics/\(songHash).json")
        #expect(outcome == .installed("@manual-lyrics/\(songHash).json"))
        #expect(peerStore.contains(forStableId: "peer-stable-id"))
        #expect(peerStore.contains(forStableId: "local-stable-id") == false, "不得按对端 stableId 落盘")
        #expect(try peerStore.readData(forStableId: "peer-stable-id") == bytes)
        #expect(peerStore.updatedAtMs(forStableId: "peer-stable-id") == 1_700_000_000_000)
    }

    // MARK: - 3. 无此歌 → 丢弃不落盘（INV-22）

    @Test("无此歌：丢弃 + 不写孤儿（收尾后不再暂存）")
    func unknownSongIsDiscardedWithoutOrphanFile() throws {
        let peerDir = try tempDir("peer")
        let store = store(in: peerDir)
        let receiver = SyncManualLyricsReceiver(
            store: store,
            mapping: mapping(contentHashByStableId: [:], stableIdByContentHash: [:])
        )
        let bytes = try lyricsBytes("对端的歌词")
        let incoming = try makeEnvelopeFile(in: try tempDir("incoming"), lyricsBytes: bytes, updatedAtMs: 42)

        let outcome = receiver.receive(tempURL: incoming, wirePath: "@manual-lyrics/deadbeef.json")
        #expect(outcome == .pending("@manual-lyrics/deadbeef.json"), "同轮先暂存（歌可能后到）")
        let flushed = receiver.flushPending()
        #expect(flushed == [.discarded("@manual-lyrics/deadbeef.json")], "收尾仍映射不到 → 丢弃（计数披露）")
        #expect(!FileManager.default.fileExists(atPath: incoming.path), "不得留临时文件")
        #expect(store.entries().isEmpty, "不得写任何孤儿文件")
    }

    // MARK: - 4. 冲突：保留最新；同时间戳保留本端

    @Test("冲突：对端更新 → 覆盖；本端更新 / 同时间戳 → 保留本端")
    func conflictKeepsNewestAndTiesGoLocal() throws {
        let hash = "cafebabecafebabecafebabecafebabecafebabecafebabecafebabecafebabe"
        let wire = "@manual-lyrics/\(hash).json"

        func run(localAt: Int64, remoteAt: Int64) throws -> (SyncManualLyricsReceiver.Outcome, Data?) {
            let peerDir = try tempDir("peer")
            let store = store(in: peerDir)
            try seedLocalLyrics(
                "本端版本", stableId: "peer-id", store: store, updatedAtMs: localAt
            )
            let remoteBytes = try lyricsBytes("对端版本")
            let incoming = try makeEnvelopeFile(
                in: try tempDir("incoming"), lyricsBytes: remoteBytes, updatedAtMs: remoteAt
            )
            let receiver = SyncManualLyricsReceiver(
                store: store,
                mapping: mapping(contentHashByStableId: [:], stableIdByContentHash: [hash: "peer-id"])
            )
            let outcome = receiver.receive(tempURL: incoming, wirePath: wire)
            return (outcome, try store.readData(forStableId: "peer-id"))
        }

        let newer = try run(localAt: 1_000, remoteAt: 2_000)
        #expect(newer.0 == .installed(wire), "对端更晚 → 覆盖")
        #expect(newer.1 == (try lyricsBytes("对端版本")))

        let older = try run(localAt: 3_000, remoteAt: 2_000)
        #expect(older.0 == .keptLocal(wire), "本端更晚 → 保留本端")
        #expect(older.1 == (try lyricsBytes("本端版本")))

        let tie = try run(localAt: 2_000, remoteAt: 2_000)
        #expect(tie.0 == .keptLocal(wire), "同时间戳 → 保留本端（两端答案唯一，不来回覆盖）")
        #expect(tie.1 == (try lyricsBytes("本端版本")))
    }

    // MARK: - 5. 容量上限

    @Test("容量：单文件 > 512KB 不编码；收到超限 → 丢弃且不落盘")
    func oversizeIsRejectedNotSilentlyDropped() throws {
        let limit = SyncManualLyricsNamespace.maxLyricsBytes
        #expect(limit == 512 * 1024)

        let tooBig = Data(repeating: 0x41, count: limit + 1)
        #expect(throws: SyncManualLyricsPayload.CodecError.tooLarge(limit + 1)) {
            _ = try SyncManualLyricsPayload.encode(lyricsBytes: tooBig, updatedAtMs: 1)
        }
        // 边界：恰好上限可编码
        #expect((try? SyncManualLyricsPayload.encode(
            lyricsBytes: Data(repeating: 0x41, count: limit), updatedAtMs: 1
        )) != nil)

        // 接收侧：信封本身超限 → 立即丢弃（不暂存、不落盘）
        let peerDir = try tempDir("peer")
        let store = store(in: peerDir)
        let receiver = SyncManualLyricsReceiver(
            store: store,
            mapping: mapping(contentHashByStableId: [:], stableIdByContentHash: ["h": "peer-id"])
        )
        let huge = try tempDir("huge").appendingPathComponent("huge.json")
        try Data(repeating: 0x20, count: SyncManualLyricsNamespace.maxEnvelopeBytes + 1).write(to: huge)
        let outcome = receiver.receive(tempURL: huge, wirePath: "@manual-lyrics/h.json")
        #expect(outcome == .discarded("@manual-lyrics/h.json"), "超限计入「丢弃」披露，不静默")
        #expect(store.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: huge.path))
    }

    // MARK: - 6. 摘要校验

    @Test("载荷：sha256 不符 → 拒绝落盘（不写坏字节）")
    func digestMismatchIsRejected() throws {
        let hash = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
        let bytes = try lyricsBytes("原始")
        let envelope = try SyncManualLyricsPayload.encode(lyricsBytes: bytes, updatedAtMs: 5)

        // 篡改摘要（模拟坏字节 / 传输损坏）
        var object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        object["sha256"] = String(repeating: "0", count: 64)
        let tampered = try JSONSerialization.data(withJSONObject: object)

        let peerDir = try tempDir("peer")
        let store = store(in: peerDir)
        let receiver = SyncManualLyricsReceiver(
            store: store,
            mapping: mapping(contentHashByStableId: [:], stableIdByContentHash: [hash: "peer-id"])
        )
        let incoming = try tempDir("incoming").appendingPathComponent("bad.json")
        try tampered.write(to: incoming)

        let outcome = receiver.receive(tempURL: incoming, wirePath: "@manual-lyrics/\(hash).json")
        #expect(outcome == .failed("@manual-lyrics/\(hash).json"))
        #expect(store.entries().isEmpty, "摘要不符绝不落库")
        #expect(!FileManager.default.fileExists(atPath: incoming.path))
    }

    @Test("载荷：版本未知 → 拒绝（不猜语义）；编码确定性（同字节同时间 ⇒ 同信封）")
    func payloadVersionAndDeterminism() throws {
        let bytes = try lyricsBytes("确定性")
        let first = try SyncManualLyricsPayload.encode(lyricsBytes: bytes, updatedAtMs: 77)
        let second = try SyncManualLyricsPayload.encode(lyricsBytes: bytes, updatedAtMs: 77)
        #expect(first == second, "确定性编码是 outbox 不反复重传的前提")

        var object = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        object["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: SyncManualLyricsPayload.CodecError.unsupportedVersion(99)) {
            _ = try SyncManualLyricsPayload.decode(future)
        }
    }

    // MARK: - 7. 投影（outbox）

    @Test("投影：孤儿（歌没了 / 无 content_hash / 超限）清掉；重建幂等")
    func outboxPrunesOrphansAndIsIdempotent() throws {
        let localDir = try tempDir("local")
        let outboxDir = try tempDir("outbox")
        let store = store(in: localDir)
        let hashA = "aaaa"
        let hashB = "bbbb"
        let mapping = mapping(
            contentHashByStableId: ["stable-a": hashA, "stable-b": hashB],
            stableIdByContentHash: [hashA: "stable-a", hashB: "stable-b"]
        )
        try seedLocalLyrics("A", stableId: "stable-a", store: store, updatedAtMs: 1_000)
        try seedLocalLyrics("B", stableId: "stable-b", store: store, updatedAtMs: 2_000)

        let outbox = SyncManualLyricsOutbox(store: store, mapping: mapping, directory: outboxDir)
        #expect(outbox.refresh().map(\.songContentHash) == [hashA, hashB])
        let snapshotA = try Data(contentsOf: outboxDir.appendingPathComponent("\(hashA).json"))
        #expect(outbox.refresh().map(\.songContentHash) == [hashA, hashB])
        #expect(try Data(contentsOf: outboxDir.appendingPathComponent("\(hashA).json")) == snapshotA,
                "同内容再刷新必须是字节不变（否则每轮都被判内容不同）")

        // 歌 B 的手工歌词被删除 → 投影清掉（不留会一直推旧版本的孤儿）
        try store.delete(forStableId: "stable-b")
        #expect(outbox.refresh().map(\.songContentHash) == [hashA])
        #expect(!FileManager.default.fileExists(atPath: outboxDir.appendingPathComponent("\(hashB).json").path))
    }

    // MARK: - 8. 补发计划（F2 vs F3 分流）

    @Test("补发计划：aligned 内容不同不推（只补不覆盖）；自制内容不同推（保留最新）")
    func resendPlannerSeparatesAlignedAndManualSemantics() throws {
        let songHash = "1234123412341234123412341234123412341234123412341234123412341234"
        let alignedPath = "@lyrics/\(songHash).json"
        let manualPath = "@manual-lyrics/\(songHash).json"
        // 对端已有这首歌（音频条目带歌曲指纹）
        let remoteAudio = ManifestEntry(relativePath: "Album/song.flac", size: 1, mtimeMs: 1, contentHash: songHash)
        let remoteEntries = [
            remoteAudio,
            ManifestEntry(relativePath: alignedPath, size: 1, mtimeMs: 1, contentHash: "old-aligned"),
            ManifestEntry(relativePath: manualPath, size: 1, mtimeMs: 1, contentHash: "old-manual"),
        ]
        let localLyrics = [
            ManifestEntry(relativePath: alignedPath, size: 2, mtimeMs: 2, contentHash: "new-aligned"),
            ManifestEntry(relativePath: manualPath, size: 2, mtimeMs: 2, contentHash: "new-manual"),
        ]
        let plan = SyncLyricsResendPlanner.plan(localLyrics: localLyrics, remoteEntries: remoteEntries)

        #expect(plan.toPush.map(\.relativePath) == [manualPath], "只有自制歌词按「更新」推；aligned 保持只补不覆盖")
        #expect(plan.present == [alignedPath, manualPath], "两侧都有 = present（计数不变）")

        // 对端没有该歌 → 自制歌词也不推（推过去只会被丢弃，制造噪音）
        let planWithoutSong = SyncLyricsResendPlanner.plan(
            localLyrics: localLyrics,
            remoteEntries: []
        )
        #expect(planWithoutSong.toPush.isEmpty)
    }

    // MARK: - 9. 披露投影

    @Test("披露：自制歌词三行（已接收 → 丢弃 → 保留本端），只出 > 0 的行")
    func disclosureRowsExposeManualCounts() {
        let rows = SyncEntityOutcomeDisclosure.lyricsRows(
            discarded: 0, pendingResend: 0, keptLocal: 0,
            manual: SyncManualLyricsTally(installed: 4, discarded: 2, keptLocal: 1)
        )
        #expect(rows.map(\.labelKey) == [
            SyncEntityOutcomeDisclosure.manualLyricsInstalledLabelKey,
            SyncEntityOutcomeDisclosure.manualLyricsDiscardedLabelKey,
            SyncEntityOutcomeDisclosure.manualLyricsKeptLocalLabelKey,
        ])
        #expect(rows.map(\.count) == [4, 2, 1])
        #expect(rows.map(\.isGap) == [false, true, false], "只有「丢弃」是缺口")
        #expect(rows[1].hintKey == SyncEntityOutcomeDisclosure.manualLyricsDiscardedHintKey)
        #expect(rows[0].hintKey == nil && rows[2].hintKey == nil)
    }
}
