//
//  SyncPlaybackRemoteModels.swift
//  TingFi
//
//  T14（2026-12-11）「iPhone 遥控 Mac 播放」协议与纯逻辑层。
//
//  帧（见 SyncFrame.swift 类型表 v6）：
//    17 = playbackCommand（iPhone → Mac，已配对会话内加密）
//    18 = playbackState  （Mac → iPhone：状态快照 / 命令应答 / 明确错误）
//
//  设计约束（任务包 T14）：
//  - 复用既有 SyncPeerSession 的配对 + 加密；本文件不碰 socket/端口。
//  - 载荷损坏 → 解码 nil；未知 version / 未知 command → 明确错误码。
//  - 所有边界值（seek / volume / limit）在执行侧钳制，不信任对端输入。
//  - revision 单调递增，iPhone 侧按严格大于丢弃乱序旧状态。
//  - 状态载荷只含可展示事实，不携带文件路径/数据库 id 等内部信息。
//
//  本文件只依赖 Foundation：TingFiMacTests 直接编译它做确定性单测。
//

import Foundation

// MARK: - 帧常量

/// 新增帧类型 rawValue（SyncFrameType 在 SyncFrame.swift 中追加）。
enum SyncPlaybackFrameKind {
    /// iPhone → Mac 播放命令
    static let commandRawValue: UInt8 = 17
    /// Mac → iPhone 播放状态 / 应答 / 错误
    static let stateRawValue: UInt8 = 18
}

// MARK: - 错误码

/// 线上错误码（稳定字符串；只增不改，便于跨版本聚合）。
enum SyncPlaybackErrorCode: String, Codable, Equatable, Sendable, CaseIterable {
    /// Mac 侧「允许已配对设备遥控播放」开关关闭（默认关）
    case disabled
    /// 会话未配对 / 未加密 / 对端不在信任表
    case notPaired = "not_paired"
    /// 载荷 version 不受支持
    case unsupportedVersion = "unsupported_version"
    /// 命令名未知
    case unknownCommand = "unknown_command"
    /// 载荷损坏 / 必填字段缺失
    case invalidPayload = "invalid_payload"
    /// stableId 在 Mac 曲库中不存在
    case notFound = "not_found"
    /// 参数非法（空搜索词 / 负索引等）
    case invalidArgument = "invalid_argument"
}

/// 命令解码错误（parse 用；router 会映射成错误帧）。
enum SyncPlaybackCodecError: Error, Equatable, Sendable {
    case malformedPayload
    case unsupportedVersion(Int)
    case unknownCommand(String)
    case invalidArgument(String)
}

// MARK: - 命令载荷

/// 命令参数（扁平可选字段；不同命令按需取用）。
struct SyncPlaybackCommandPayload: Codable, Equatable, Sendable {
    var seconds: Double?
    var volume: Double?
    var index: Int?
    var stableID: String?
    var query: String?
    var limit: Int?
    var queueStableIDs: [String]?

    init(
        seconds: Double? = nil,
        volume: Double? = nil,
        index: Int? = nil,
        stableID: String? = nil,
        query: String? = nil,
        limit: Int? = nil,
        queueStableIDs: [String]? = nil
    ) {
        self.seconds = seconds
        self.volume = volume
        self.index = index
        self.stableID = stableID
        self.query = query
        self.limit = limit
        self.queueStableIDs = queueStableIDs
    }
}

/// 线上命令信封（version + requestId + command + payload）。
struct SyncPlaybackCommandEnvelope: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var requestID: UInt64
    var command: String
    var payload: SyncPlaybackCommandPayload?

    /// 损坏/非 JSON → nil（不崩）。
    static func decode(from data: Data) -> SyncPlaybackCommandEnvelope? {
        try? JSONDecoder().decode(SyncPlaybackCommandEnvelope.self, from: data)
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

/// 已解析的强类型命令（执行侧唯一入口）。
enum SyncPlaybackCommand: Equatable, Sendable {
    case hello
    case toggle
    case play
    case pause
    case next
    case previous
    case seek(seconds: Double)
    case setVolume(Double)
    case fetchQueue
    case jumpToQueueIndex(Int)
    case playTrack(stableID: String, queueStableIDs: [String])
    case searchLibrary(query: String, limit: Int)

    var kind: String {
        switch self {
        case .hello: return "hello"
        case .toggle: return "toggle"
        case .play: return "play"
        case .pause: return "pause"
        case .next: return "next"
        case .previous: return "previous"
        case .seek: return "seek"
        case .setVolume: return "setVolume"
        case .fetchQueue: return "fetchQueue"
        case .jumpToQueueIndex: return "jumpToQueueIndex"
        case .playTrack: return "playTrack"
        case .searchLibrary: return "searchLibrary"
        }
    }

    var mutatesPlayback: Bool {
        switch self {
        case .toggle, .play, .pause, .next, .previous, .seek,
             .setVolume, .jumpToQueueIndex, .playTrack:
            return true
        case .hello, .fetchQueue, .searchLibrary:
            return false
        }
    }

    /// 命令 → 线上信封（编码侧唯一入口）。
    static func envelope(for command: SyncPlaybackCommand, requestID: UInt64) -> SyncPlaybackCommandEnvelope {
        var payload: SyncPlaybackCommandPayload?
        switch command {
        case .hello, .toggle, .play, .pause, .next, .previous, .fetchQueue:
            payload = nil
        case let .seek(seconds):
            payload = SyncPlaybackCommandPayload(seconds: seconds)
        case let .setVolume(volume):
            payload = SyncPlaybackCommandPayload(volume: volume)
        case let .jumpToQueueIndex(index):
            payload = SyncPlaybackCommandPayload(index: index)
        case let .playTrack(stableID, queueStableIDs):
            payload = SyncPlaybackCommandPayload(stableID: stableID, queueStableIDs: queueStableIDs.isEmpty ? nil : queueStableIDs)
        case let .searchLibrary(query, limit):
            payload = SyncPlaybackCommandPayload(query: query, limit: limit)
        }
        return SyncPlaybackCommandEnvelope(
            version: SyncPlaybackCommandEnvelope.currentVersion,
            requestID: requestID,
            command: command.kind,
            payload: payload
        )
    }
}

/// 命令语义解析（版本 + 命令名 + 参数校验）。
enum SyncPlaybackCommandCodec {
    static func parse(_ envelope: SyncPlaybackCommandEnvelope) throws -> SyncPlaybackCommand {
        guard envelope.version == SyncPlaybackCommandEnvelope.currentVersion else {
            throw SyncPlaybackCodecError.unsupportedVersion(envelope.version)
        }
        let payload = envelope.payload
        switch envelope.command {
        case "hello": return .hello
        case "toggle": return .toggle
        case "play": return .play
        case "pause": return .pause
        case "next": return .next
        case "previous": return .previous
        case "fetchQueue": return .fetchQueue
        case "seek":
            guard let seconds = payload?.seconds, seconds.isFinite else {
                throw SyncPlaybackCodecError.invalidArgument("seconds")
            }
            return .seek(seconds: seconds)
        case "setVolume":
            guard let volume = payload?.volume, volume.isFinite else {
                throw SyncPlaybackCodecError.invalidArgument("volume")
            }
            return .setVolume(volume)
        case "jumpToQueueIndex":
            guard let index = payload?.index, index >= 0 else {
                throw SyncPlaybackCodecError.invalidArgument("index")
            }
            return .jumpToQueueIndex(index)
        case "playTrack":
            guard let stableID = payload?.stableID?
                .trimmingCharacters(in: .whitespacesAndNewlines), !stableID.isEmpty
            else {
                throw SyncPlaybackCodecError.invalidArgument("stableID")
            }
            return .playTrack(stableID: stableID, queueStableIDs: payload?.queueStableIDs ?? [])
        case "searchLibrary":
            let query = (payload?.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                throw SyncPlaybackCodecError.invalidArgument("query")
            }
            let limit = SyncPlaybackLimits.clampSearchLimit(payload?.limit ?? 20)
            return .searchLibrary(query: query, limit: limit)
        default:
            throw SyncPlaybackCodecError.unknownCommand(envelope.command)
        }
    }
}

// MARK: - 状态载荷

/// 曲目展示事实（不含路径 / 数据库主键）。
struct SyncPlaybackTrack: Codable, Equatable, Sendable {
    var stableID: String
    var title: String
    var artist: String?
    var album: String?
    var duration: Double
    /// 当前曲封面缩略图（JPEG，仅整快照 / 切歌时携带；列表常驻推送为 nil）。
    var artworkJPEG: Data?

    init(
        stableID: String,
        title: String,
        artist: String? = nil,
        album: String? = nil,
        duration: Double = 0,
        artworkJPEG: Data? = nil
    ) {
        self.stableID = stableID
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkJPEG = artworkJPEG
    }
}

/// 队列窗口：最多 N 条 + 总数 + 绝对起始下标（大队列不整包传）。
struct SyncPlaybackQueueWindow: Codable, Equatable, Sendable {
    var offset: Int
    var total: Int
    var currentIndex: Int?
    var items: [SyncPlaybackTrack]

    static let empty = SyncPlaybackQueueWindow(offset: 0, total: 0, currentIndex: nil, items: [])

    /// 以当前曲为中心截取窗口（最多 maxItems 条）。
    static func make(
        items: [SyncPlaybackTrack],
        currentIndex: Int?,
        maxItems: Int = SyncPlaybackLimits.maxQueueItems
    ) -> SyncPlaybackQueueWindow {
        let total = items.count
        guard total > 0 else { return .empty }
        let limit = min(max(maxItems, 1), SyncPlaybackLimits.maxQueueItems)
        let index = currentIndex.flatMap { $0 >= 0 && $0 < total ? $0 : nil }
        let count = min(limit, total)
        let half = count / 2
        let rawStart = (index ?? 0) - half
        let start = min(max(rawStart, 0), total - count)
        let window = Array(items[start ..< (start + count)])
        return SyncPlaybackQueueWindow(
            offset: start,
            total: total,
            currentIndex: index,
            items: window
        )
    }
}

/// 播放状态快照。
struct SyncPlaybackState: Codable, Equatable, Sendable {
    var currentTrack: SyncPlaybackTrack?
    var position: Double
    var isPlaying: Bool
    var volume: Double
    var queue: SyncPlaybackQueueWindow
    var updatedAtMillis: Int64

    static func empty(nowMillis: Int64 = 0) -> SyncPlaybackState {
        SyncPlaybackState(
            currentTrack: nil,
            position: 0,
            isPlaying: false,
            volume: 0,
            queue: .empty,
            updatedAtMillis: nowMillis
        )
    }

    /// 合并 incoming 状态与上一份快照：常驻推送不带封面（artworkJPEG=nil），
    /// 同曲时继承上一份封面；切歌不继承，自带封面优先。
    func preservingArtwork(from previous: SyncPlaybackState?) -> SyncPlaybackState {
        guard var incomingTrack = currentTrack,
              incomingTrack.artworkJPEG == nil,
              let previousTrack = previous?.currentTrack,
              previousTrack.stableID == incomingTrack.stableID,
              let previousArtwork = previousTrack.artworkJPEG
        else { return self }
        incomingTrack.artworkJPEG = previousArtwork
        var merged = self
        merged.currentTrack = incomingTrack
        return merged
    }
}

/// Mac → iPhone 状态 / 应答 / 错误信封。
struct SyncPlaybackStateEnvelope: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    /// 状态快照版本（严格递增）；应答/错误为 0。
    var revision: UInt64
    /// 对端 requestID 回显（状态推送为 nil）。
    var requestID: UInt64?
    /// 非 nil = 明确错误（SyncPlaybackErrorCode）。
    var error: String?
    /// 状态快照（应答/错误为 nil）。
    var state: SyncPlaybackState?
    /// 搜索结果（仅 searchLibrary 应答）。
    var searchResults: [SyncPlaybackTrack]?
    var query: String?

    static func failure(_ code: SyncPlaybackErrorCode, requestID: UInt64?) -> SyncPlaybackStateEnvelope {
        SyncPlaybackStateEnvelope(
            version: currentVersion,
            revision: 0,
            requestID: requestID,
            error: code.rawValue,
            state: nil,
            searchResults: nil,
            query: nil
        )
    }

    static func ack(requestID: UInt64) -> SyncPlaybackStateEnvelope {
        SyncPlaybackStateEnvelope(
            version: currentVersion,
            revision: 0,
            requestID: requestID,
            error: nil,
            state: nil,
            searchResults: nil,
            query: nil
        )
    }

    static func state(
        _ state: SyncPlaybackState,
        revision: UInt64,
        requestID: UInt64? = nil
    ) -> SyncPlaybackStateEnvelope {
        SyncPlaybackStateEnvelope(
            version: currentVersion,
            revision: revision,
            requestID: requestID,
            error: nil,
            state: state,
            searchResults: nil,
            query: nil
        )
    }

    static func search(
        _ results: [SyncPlaybackTrack],
        query: String,
        requestID: UInt64
    ) -> SyncPlaybackStateEnvelope {
        SyncPlaybackStateEnvelope(
            version: currentVersion,
            revision: 0,
            requestID: requestID,
            error: nil,
            state: nil,
            searchResults: results,
            query: query
        )
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// 损坏 / 未知 version → nil（iPhone 侧丢弃，不崩）。
    static func decode(from data: Data) -> SyncPlaybackStateEnvelope? {
        guard let envelope = try? JSONDecoder().decode(SyncPlaybackStateEnvelope.self, from: data),
              envelope.version == currentVersion
        else { return nil }
        return envelope
    }
}

// MARK: - 边界值（执行侧唯一钳制入口）

enum SyncPlaybackLimits {
    /// 单次状态推送最多携带的队列条数（大队列只传当前附近窗口）。
    static let maxQueueItems = 200
    /// 搜索 limit 上限（任务口径 1...50）。
    static let maxSearchLimit = 50
    static let minSearchLimit = 1

    /// seek 钳到 0...duration（duration <= 0 / 非有限 → 0）。
    static func clampSeek(_ seconds: Double, duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, 0), duration)
    }

    /// volume 钳到 0...1（NaN → 0）。
    static func clampVolume(_ volume: Double) -> Double {
        guard volume.isFinite else { return 0 }
        return min(max(volume, 0), 1)
    }

    /// 搜索 limit 钳到 1...50。
    static func clampSearchLimit(_ limit: Int) -> Int {
        min(max(limit, minSearchLimit), maxSearchLimit)
    }
}

// MARK: - revision 乱序门

/// 严格大于才接受；相等/更旧一律丢弃（乱序覆盖防线）。
struct SyncPlaybackRevisionGate: Equatable, Sendable {
    private(set) var lastRevision: UInt64 = 0

    mutating func accept(_ revision: UInt64) -> Bool {
        guard revision > lastRevision else { return false }
        lastRevision = revision
        return true
    }
}

/// 状态 revision 签发器（Mac 侧；router 应答与 host 周期推送共用，只在主 actor 使用）。
final class SyncPlaybackRevisionCounter {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

// MARK: - 授权判定

enum SyncPlaybackAuthorization: Equatable, Sendable {
    case allowed
    case rejected(SyncPlaybackErrorCode)
}

enum SyncPlaybackAccessPolicy {
    /// 顺序：未配对优先 → 开关关闭。两者都不泄露内部原因。
    static func decide(isPaired: Bool, isEnabled: Bool) -> SyncPlaybackAuthorization {
        guard isPaired else { return .rejected(.notPaired) }
        guard isEnabled else { return .rejected(.disabled) }
        return .allowed
    }
}

// MARK: - 执行入口（Mac 宿主注入替身；生产唯一 conformance = PlayerEnginePlaybackRemote）

@MainActor
protocol SyncPlaybackCommandExecuting: AnyObject {
    func makeSnapshot(maxQueueItems: Int, includeArtwork: Bool) async -> SyncPlaybackState
    func execute(_ command: SyncPlaybackCommand) async -> SyncPlaybackExecutionResult
    func search(query: String, limit: Int) -> [SyncPlaybackTrack]
}

enum SyncPlaybackExecutionResult: Equatable, Sendable {
    case applied
    case notFound
    case invalidArgument
}

// MARK: - 命令路由（唯一命令处理入口；无会话/网络依赖，可确定性单测）

@MainActor
final class SyncPlaybackCommandRouter {
    let executor: any SyncPlaybackCommandExecuting
    private let isPaired: @Sendable () -> Bool
    private let isEnabled: @Sendable () -> Bool
    private let revisions: SyncPlaybackRevisionCounter

    init(
        executor: any SyncPlaybackCommandExecuting,
        isPaired: @escaping @Sendable () -> Bool,
        isEnabled: @escaping @Sendable () -> Bool,
        revisions: SyncPlaybackRevisionCounter = SyncPlaybackRevisionCounter()
    ) {
        self.executor = executor
        self.isPaired = isPaired
        self.isEnabled = isEnabled
        self.revisions = revisions
    }

    var access: SyncPlaybackAuthorization {
        SyncPlaybackAccessPolicy.decide(isPaired: isPaired(), isEnabled: isEnabled())
    }

    /// 处理一条原始命令载荷，返回必须回发的状态/应答/错误信封。
    func route(_ payload: Data) async -> SyncPlaybackStateEnvelope {
        guard let envelope = SyncPlaybackCommandEnvelope.decode(from: payload) else {
            return .failure(.invalidPayload, requestID: nil)
        }
        switch access {
        case let .rejected(code):
            return .failure(code, requestID: envelope.requestID)
        case .allowed:
            break
        }
        guard envelope.version == SyncPlaybackCommandEnvelope.currentVersion else {
            return .failure(.unsupportedVersion, requestID: envelope.requestID)
        }
        let command: SyncPlaybackCommand
        do {
            command = try SyncPlaybackCommandCodec.parse(envelope)
        } catch let error as SyncPlaybackCodecError {
            return .failure(Self.code(for: error), requestID: envelope.requestID)
        } catch {
            return .failure(.invalidPayload, requestID: envelope.requestID)
        }

        switch command {
        case .hello, .fetchQueue:
            let snapshot = await executor.makeSnapshot(
                maxQueueItems: SyncPlaybackLimits.maxQueueItems,
                includeArtwork: true
            )
            return .state(snapshot, revision: revisions.next(), requestID: envelope.requestID)

        case let .searchLibrary(query, limit):
            let results = executor.search(query: query, limit: limit)
            return .search(results, query: query, requestID: envelope.requestID)

        case let .seek(seconds):
            let snapshot = await executor.makeSnapshot(maxQueueItems: 0, includeArtwork: false)
            let duration = snapshot.currentTrack?.duration ?? 0
            let clamped = SyncPlaybackLimits.clampSeek(seconds, duration: duration)
            return await apply(.seek(seconds: clamped), requestID: envelope.requestID)

        case let .setVolume(volume):
            return await apply(.setVolume(SyncPlaybackLimits.clampVolume(volume)),
                               requestID: envelope.requestID)

        default:
            return await apply(command, requestID: envelope.requestID)
        }
    }

    /// 生成一条状态推送信封（host 周期推送 / 变化推送共用；revision 单调）。
    func stateEnvelope(_ snapshot: SyncPlaybackState) -> SyncPlaybackStateEnvelope {
        .state(snapshot, revision: revisions.next())
    }

    private func apply(
        _ command: SyncPlaybackCommand,
        requestID: UInt64
    ) async -> SyncPlaybackStateEnvelope {
        switch await executor.execute(command) {
        case .applied:
            return .ack(requestID: requestID)
        case .notFound:
            return .failure(.notFound, requestID: requestID)
        case .invalidArgument:
            return .failure(.invalidArgument, requestID: requestID)
        }
    }

    private static func code(for error: SyncPlaybackCodecError) -> SyncPlaybackErrorCode {
        switch error {
        case .malformedPayload: return .invalidPayload
        case .unsupportedVersion: return .unsupportedVersion
        case .unknownCommand: return .unknownCommand
        case .invalidArgument: return .invalidArgument
        }
    }
}
