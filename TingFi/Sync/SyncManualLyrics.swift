//
//  SyncManualLyrics.swift
//  TingFi
//
//  T4（批 2C，2026-12-11）**自制歌词随歌同步**的纯逻辑：线上命名空间 + 载荷编解码 + 冲突判定。
//
//  ════════════════════════════════════════════════════════════════════════════
//  契约（docs/sync-contract.md §2 F3 自制歌词）
//  ════════════════════════════════════════════════════════════════════════════
//  | 用户可见承诺 | 一端手工保存的歌词，在另一端同一首歌上出现            |
//  | 权威端与冲突 | **保留对端最新**（按载荷里的更新时间）；同时间戳保留本端 |
//  | 删除         | 不传播（与全实体通用规则一致）                       |
//  | 方向         | 推送：桌面 → 移动自动（复用 F2 补发轮）；反向仍走既有「从设备取回」显式例外 |
//  | 失败披露     | 自制歌词「已接收 / 丢弃 / 保留本端」计数上屏（五语）  |
//  | 身份键       | 歌曲 `content_hash`（INV-21）——本端 stableId **永不上线** |
//
//  ════════════════════════════════════════════════════════════════════════════
//  为什么单独一个命名空间（`@manual-lyrics/`，不复用 `@lyrics/`）
//  ════════════════════════════════════════════════════════════════════════════
//  `@lyrics/` 的契约是「只补不覆盖」（F2）：两侧都有就谁也不动。自制歌词是**用户手写内容**，
//  必须按时间戳覆盖更旧的一侧；把两种语义塞进同一命名空间，只能靠「路径前缀再分叉」区分，
//  等于把一条 wire 语义拆成两条互斥规则（改一处悄悄改另一处）。分开命名空间后：
//  - 对账/补发/接收都按命名空间分流，**F2 的行为逐字不变**（它的过滤器仍只认 `@lyrics/`）；
//  - 两侧同时存在同一首歌的对齐产物与自制歌词时，读取优先级仍由 `LyricsManager` 决定
//    （aligned 同源优先，见该文件），同步层**不改读取优先级**。
//
//  ════════════════════════════════════════════════════════════════════════════
//  为什么载荷是信封（字节 + 更新时间 + 摘要）而不是裸 Lyrics JSON
//  ════════════════════════════════════════════════════════════════════════════
//  冲突规则需要「谁更新」。manifest（帧 11）与推送声明（帧 14）**没有**可用的更新时间字段，
//  而本批硬约束是**不加帧、不给帧加字段** ⇒ 元数据只能放进文件字节里。信封同时给了：
//  - `lyrics`：本端歌词文件的**原始字节**（base64）——接收侧落盘后与发送侧逐字节相同；
//  - `updatedAtMs`：更新时间（发送侧 = 自制歌词文件的 mtime，两端同一口径）；
//  - `sha256`：原始字节摘要——接收侧装盘前自校验，坏字节不落库。
//
//  纯逻辑（零 IO、零 DB），可无模拟器直编。
//

import Foundation

/// 一轮同步里自制歌词（F3）的三类事实计数（披露投影的唯一入参形状）。
///
/// 打包成结构体而不是三个裸 Int：`SyncEntityOutcomeDisclosure.lyricsRows` 已有三个
/// 对齐歌词计数，再平铺三个会让行工厂成六参数函数（swiftlint 也会红）。
struct SyncManualLyricsTally: Equatable, Sendable {
    /// 已接收安装
    var installed: Int = 0
    /// 丢弃（本端无此歌 / 超限）
    var discarded: Int = 0
    /// 保留本端（本端更新或同时间戳）
    var keptLocal: Int = 0
}
// MARK: - 线上命名空间

/// 自制歌词的 wire 路径命名空间（`@manual-lyrics/{歌曲 content_hash}.json`）。
enum SyncManualLyricsNamespace {
    /// 命名空间前缀（含结尾 `/`）。与 `@lyrics/` 分开：冲突语义不同（见文件头）。
    static let prefix = "@manual-lyrics/"
    /// 扩展名（与本地歌词文件形态一致）。
    static let fileExtension = "json"
    /// **单文件容量上限**（原始歌词字节）：512 KB。超限不参与同步（接收侧计入「丢弃」披露）。
    static let maxLyricsBytes = 512 * 1024
    /// 信封字节上限（base64 膨胀 ~4/3 + 元数据余量）：解码前先按它拒绝，避免为超限载荷分配内存。
    static let maxEnvelopeBytes = maxLyricsBytes * 4 / 3 + 4096

    /// 是否属于自制歌词命名空间（先规范化，`./@manual-lyrics/...` 也算）。
    static func isManualLyricsPath(_ relativePath: String) -> Bool {
        guard let normalized = SyncManifestGenerator.normalizeRelativePath(relativePath) else { return false }
        return normalized.hasPrefix(prefix)
    }

    /// 歌曲 content_hash → wire 路径（hash 非法 = nil）。
    static func wirePath(songContentHash: String) -> String? {
        guard isValidContentHash(songContentHash) else { return nil }
        return "\(prefix)\(songContentHash).\(fileExtension)"
    }

    /// wire 路径 → 歌曲 content_hash（非本命名空间 / 形态非法 = nil）。
    /// 只接受**单层**文件名（`@manual-lyrics/a/b.json` 与 `..` 一律 nil）。
    static func songContentHash(fromWirePath relativePath: String) -> String? {
        guard let normalized = SyncManifestGenerator.normalizeRelativePath(relativePath) else { return nil }
        guard normalized.hasPrefix(prefix) else { return nil }
        let remainder = String(normalized.dropFirst(prefix.count))
        guard !remainder.isEmpty, !remainder.contains("/") else { return nil }
        let stem = (remainder as NSString).deletingPathExtension
        let ext = (remainder as NSString).pathExtension
        guard ext == fileExtension, isValidContentHash(stem) else { return nil }
        return stem
    }

    /// content_hash 形态校验：复用 aligned 歌词的同一条口径（**不另写一套字符集**）。
    static func isValidContentHash(_ hash: String) -> Bool {
        SyncLyricsNamespace.isValidContentHash(hash)
    }

    /// 显式 wire 路径 → 集合期望（直接作为歌词条目纳入，不经歌曲映射）。
    /// 放在命名空间里：判定与条目形状同源，调用点（SyncCollectionExpander）不再各写一份。
    static func collectionExpectation(wirePath: String) -> SyncCollectionExpectation {
        SyncCollectionExpectation(
            relativePath: wirePath,
            contentHash: songContentHash(fromWirePath: wirePath),
            isLyrics: true
        )
    }
}

// MARK: - 载荷（信封）

/// 自制歌词的线上载荷：原始字节 + 更新时间 + 摘要。
struct SyncManualLyricsPayload: Codable, Equatable, Sendable {
    /// 当前载荷版本。
    static let currentVersion = 1

    enum CodecError: Error, Equatable {
        /// 原始歌词超过容量上限（值 = 实际字节数）
        case tooLarge(Int)
        /// 信封超过容量上限 / 解不开
        case malformed(String)
        /// 版本不认识（未来端的载荷）
        case unsupportedVersion(Int)
        /// 摘要与字节不符（坏字节 / 传输损坏）
        case digestMismatch(expected: String, actual: String)
    }

    /// 载荷版本（未来兼容用；未知版本按「不应用」处理，绝不猜）。
    var version: Int
    /// 更新时间（毫秒 since 1970；发送侧 = 自制歌词文件 mtime）。
    var updatedAtMs: Int64
    /// `lyrics` 的 SHA-256（小写 hex）。
    var sha256: String
    /// 本端歌词文件原始字节（JSONEncoder 以 base64 编码）。
    var lyrics: Data

    /// 编码（**确定性**：`.sortedKeys` —— 同样的字节与时间得到同样的信封，
    /// 否则 outbox 每次对账都会「内容不同」而反复重传）。
    static func encode(lyricsBytes: Data, updatedAtMs: Int64) throws -> Data {
        guard lyricsBytes.count <= SyncManualLyricsNamespace.maxLyricsBytes else {
            throw CodecError.tooLarge(lyricsBytes.count)
        }
        let payload = SyncManualLyricsPayload(
            version: currentVersion,
            updatedAtMs: updatedAtMs,
            sha256: SyncFileChecksum.sha256Hex(of: lyricsBytes),
            lyrics: lyricsBytes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(payload)
    }

    /// 解码 + 自校验（版本 / 容量 / 摘要）。**任何一项不过都不返回字节**。
    static func decode(_ envelope: Data) throws -> SyncManualLyricsPayload {
        guard envelope.count <= SyncManualLyricsNamespace.maxEnvelopeBytes else {
            throw CodecError.tooLarge(envelope.count)
        }
        let payload: SyncManualLyricsPayload
        do {
            payload = try JSONDecoder().decode(SyncManualLyricsPayload.self, from: envelope)
        } catch {
            throw CodecError.malformed("\(error)")
        }
        guard payload.version == currentVersion else {
            throw CodecError.unsupportedVersion(payload.version)
        }
        guard payload.lyrics.count <= SyncManualLyricsNamespace.maxLyricsBytes else {
            throw CodecError.tooLarge(payload.lyrics.count)
        }
        let actual = SyncFileChecksum.sha256Hex(of: payload.lyrics)
        guard actual.caseInsensitiveCompare(payload.sha256) == .orderedSame else {
            throw CodecError.digestMismatch(expected: payload.sha256, actual: actual)
        }
        return payload
    }
}

// MARK: - manifest 纳入

/// 自制歌词投影 → manifest 条目（含 collection 过滤）。
enum SyncManualLyricsManifest {
    /// 全部可同步自制歌词 → manifest 条目（按 wire 路径升序）。
    ///
    /// ⚠️ 本函数会先 `outbox.refresh()`：它是「本端歌词真值 → wire 投影」的**唯一清单处**，
    /// 放在这里意味着**任何保存路径都不必记得手动写 outbox**（漏写就会「保存了但同步不到」）。
    /// - contentHash：信封文件自身 SHA-256（内容比对用；算不出 = nil = 保守判需拉取）。
    /// - stableId：本端歌曲 stableId（单端信息，不参与对账）。
    static func entries(outbox: SyncManualLyricsOutbox) -> [ManifestEntry] {
        outbox.refresh().compactMap { entry in
            guard let wirePath = SyncManualLyricsNamespace.wirePath(songContentHash: entry.songContentHash)
            else { return nil }
            return ManifestEntry(
                relativePath: wirePath,
                size: entry.size,
                mtimeMs: entry.mtimeMs,
                contentHash: try? SyncFileChecksum.sha256Hex(ofFile: entry.fileURL),
                stableId: entry.stableId
            )
        }
    }

    /// 集合过滤后的 manifest 条目（Host 应答 manifest 用）。
    static func entries(
        outbox: SyncManualLyricsOutbox,
        collection: SyncCollection,
        members: SyncCollectionMembers = SyncCollectionMembers()
    ) -> [ManifestEntry] {
        collection.filter(entries(outbox: outbox), members: members)
    }
}

// MARK: - 冲突判定

/// 自制歌词的冲突规则（**唯一实现**）：保留最新；同时间戳保留本端。
enum SyncManualLyricsConflict {
    enum Decision: Equatable, Sendable {
        /// 对端更新（或本端没有）→ 装对端
        case installRemote
        /// 本端更晚 / 同时刻 → 保留本端（不覆盖）
        case keepLocal
    }

    /// - Parameters:
    ///   - remoteUpdatedAtMs: 对端载荷里的更新时间
    ///   - localUpdatedAtMs: 本端自制歌词文件的 mtime（nil = 本端没有）
    /// - 判据：严格大于才覆盖 —— 同时刻保留本端（两端都能给出确定答案，不会来回覆盖）。
    static func decide(remoteUpdatedAtMs: Int64, localUpdatedAtMs: Int64?) -> Decision {
        guard let localUpdatedAtMs else { return .installRemote }
        return remoteUpdatedAtMs > localUpdatedAtMs ? .installRemote : .keepLocal
    }
}

// MARK: - 拉取账目

extension SyncLibraryPullSummary {
    /// 记一笔自制歌词安装结论（调用方持锁；纯账目，不做 IO）。
    /// 返回需要回调上层的已装盘 wire 路径（仅 installed 有；回调须在解锁后执行）。
    mutating func record(manualOutcome: SyncManualLyricsReceiver.Outcome) -> String? {
        switch manualOutcome {
        case let .installed(wirePath):
            manualLyricsInstalled.append(wirePath)
            return wirePath
        case .pending:
            return nil // 本端歌曲还没入库：本轮收尾时再试一次映射
        case let .discarded(wirePath):
            manualLyricsDiscarded.append(wirePath)
        case let .keptLocal(wirePath):
            manualLyricsKeptLocal.append(wirePath)
        case let .failed(wirePath):
            failed.append(
                SyncFileFetchFailure(relativePath: wirePath, reason: SyncFetchFailureReason.sendFailed)
            )
        }
        return nil
    }
}
