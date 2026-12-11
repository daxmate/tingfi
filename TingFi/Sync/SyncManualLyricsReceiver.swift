//
//  SyncManualLyricsReceiver.swift
//  TingFi
//
//  T4（批 2C，2026-12-11）**收到的自制歌词安装编排**（控制器与被动端共用同一实现，
//  与 `SyncLyricsReceiver`（aligned）同形、语义不同）。
//
//  ════════════════════════════════════════════════════════════════════════════
//  语义（docs/sync-contract.md §2 F3）
//  ════════════════════════════════════════════════════════════════════════════
//  - 收到的是 wire 路径 `@manual-lyrics/{歌曲 content_hash}.json` 的信封字节：
//    content_hash → 本端 stableId（`SyncLyricsContentMapping`，唯一身份入口）→ 落进
//    `ManualLyricsStore`（`{stableId}.json`，mtime = 载荷里的更新时间）。
//  - **冲突 = 保留最新**（`SyncManualLyricsConflict`）：对端更晚才覆盖；同时间戳保留本端。
//    与 aligned 的「只补不覆盖」**刻意不同**（那张是派生内容，这张是用户手写内容）。
//  - **本端没有这首歌 → 丢弃 + 计数**（INV-22：绝不写孤儿）；会话内先暂存，收尾再试一次
//    （同轮「歌比歌词后到」），收尾后仍不行 → 丢弃（下一次连接会从对端 manifest 重新拉到，自愈）。
//  - **超限 / 坏载荷不落库**：> `maxLyricsBytes` 计入「丢弃」；摘要校验失败 → `.failed`
//    （进失败清单，两份披露都可见——绝不静默）。
//  - 不传播删除。
//
//  线程：会话线程同步驱动；内部状态用锁保护（同一实现被 pull / passive 两条路径共用）。
//

import Foundation

/// 接收自制歌词的安装编排（线程安全）。
final class SyncManualLyricsReceiver {
    /// 一次接收/重试的结论。
    enum Outcome: Equatable, Sendable {
        /// 已落进本端自制歌词库（值 = wire 路径）
        case installed(String)
        /// 本端更晚 / 同时刻 → 保留本端（对端字节未落库）
        case keptLocal(String)
        /// 本端还没有对应歌曲 → 已暂存，待收尾时重试
        case pending(String)
        /// 未落库并丢弃（本端无此歌 / 超限）——计入披露
        case discarded(String)
        /// 载荷坏 / 摘要不符 / 写盘失败（值 = wire 路径）
        case failed(String)
    }

    private let store: ManualLyricsStore
    private let mapping: SyncLyricsContentMapping
    private let fileManager: FileManager
    private let lock = NSLock()

    /// 已收到但本端歌曲尚未入库的歌词（收尾时再试一次映射）
    private var pending: [(wirePath: String, fileURL: URL)] = []
    /// 是否已收尾（收尾后到的歌词不再暂存，直接按「映射不到就丢」处理）
    private var finalized = false

    init(
        store: ManualLyricsStore,
        mapping: SyncLyricsContentMapping,
        fileManager: FileManager = .default
    ) {
        self.store = store
        self.mapping = mapping
        self.fileManager = fileManager
    }

    var isFinalized: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finalized
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    /// 收到一个自制歌词文件（临时文件 URL + 其 wire 路径）。
    func receive(tempURL: URL, wirePath: String) -> Outcome {
        switch install(tempURL, wirePath: wirePath) {
        case .installed:
            return .installed(wirePath)
        case .keptLocal:
            try? fileManager.removeItem(at: tempURL)
            return .keptLocal(wirePath)
        case .failed:
            try? fileManager.removeItem(at: tempURL)
            return .failed(wirePath)
        case .discarded:
            try? fileManager.removeItem(at: tempURL)
            return .discarded(wirePath)
        case .orphan:
            lock.lock()
            let alreadyFinalized = finalized
            if !alreadyFinalized {
                pending.append((wirePath: wirePath, fileURL: tempURL))
            }
            lock.unlock()
            if alreadyFinalized {
                try? fileManager.removeItem(at: tempURL)
                return .discarded(wirePath)
            }
            return .pending(wirePath)
        }
    }

    /// 轮次收尾：暂存歌词再试一次映射，仍不行则丢弃。收尾后进入终态。
    func flushPending() -> [Outcome] {
        lock.lock()
        finalized = true
        let items = pending
        pending = []
        lock.unlock()

        return items.map { item in
            switch install(item.fileURL, wirePath: item.wirePath) {
            case .installed:
                return .installed(item.wirePath)
            case .keptLocal:
                try? fileManager.removeItem(at: item.fileURL)
                return .keptLocal(item.wirePath)
            case .orphan, .discarded:
                try? fileManager.removeItem(at: item.fileURL)
                return .discarded(item.wirePath)
            case .failed:
                try? fileManager.removeItem(at: item.fileURL)
                return .failed(item.wirePath)
            }
        }
    }

    /// 丢弃所有暂存临时文件（会话关闭 / 服务停止；已落库的歌词不受影响）。
    func cancel() {
        lock.lock()
        let items = pending
        pending = []
        lock.unlock()
        for item in items {
            try? fileManager.removeItem(at: item.fileURL)
        }
    }

    // MARK: 单次安装尝试

    private enum InstallOutcome {
        case installed
        case keptLocal
        /// 本端还没有对应歌曲
        case orphan
        /// 立即丢弃（超限——不暂存，超限与「歌还没到」无关）
        case discarded
        case failed
    }

    private func install(_ tempURL: URL, wirePath: String) -> InstallOutcome {
        guard let songHash = SyncManualLyricsNamespace.songContentHash(fromWirePath: wirePath),
              let stableId = mapping.stableIdForContentHash(songHash)
        else { return .orphan }

        let envelope: Data
        do {
            envelope = try Data(contentsOf: tempURL)
        } catch {
            AppLog.warn(.sync, "⚠️ 自制歌词读取失败：\(wirePath): \(error)")
            return .failed
        }
        // 超限 = 不参与同步（不静默：调用方计入「丢弃」披露）。先判长度再解码，避免为超大载荷分配内存。
        guard envelope.count <= SyncManualLyricsNamespace.maxEnvelopeBytes else {
            AppLog.warn(.sync, "⚠️ 自制歌词超限丢弃：\(wirePath)（\(envelope.count) 字节）")
            return .discarded
        }
        let payload: SyncManualLyricsPayload
        do {
            payload = try SyncManualLyricsPayload.decode(envelope)
        } catch SyncManualLyricsPayload.CodecError.tooLarge {
            // 信封能解开但内层字节超限：同样立即丢弃（不暂存）。
            AppLog.warn(.sync, "⚠️ 自制歌词超限丢弃：\(wirePath)")
            return .discarded
        } catch {
            AppLog.warn(.sync, "⚠️ 自制歌词载荷不可用：\(wirePath): \(error)")
            return .failed
        }

        let decision = SyncManualLyricsConflict.decide(
            remoteUpdatedAtMs: payload.updatedAtMs,
            localUpdatedAtMs: store.updatedAtMs(forStableId: stableId)
        )
        guard case .installRemote = decision else { return .keptLocal }

        do {
            try store.install(payload.lyrics, forStableId: stableId, updatedAtMs: payload.updatedAtMs)
        } catch {
            AppLog.warn(.sync, "⚠️ 自制歌词落盘失败：\(wirePath): \(error)")
            return .failed
        }
        // 内存侧刷新：**只发通知**（订阅方 = LyricsManager，负责 actor 内重读磁盘）；
        // 同步层不直接引用 LyricsManager（见 AppNotifications 里那条通知的注释）。
        NotificationCenter.default.post(name: .manualLyricsInstalledFromSync, object: stableId)
        NotificationCenter.default.post(name: .lyricsDidChange, object: stableId)
        AppLog.info(.sync, "📝 自制歌词已接收：\(stableId)（wire=\(wirePath)）")
        return .installed
    }
}
