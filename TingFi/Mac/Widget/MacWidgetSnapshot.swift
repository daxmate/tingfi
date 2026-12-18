//
//  MacWidgetSnapshot.swift
//  TingFi
//
//  macOS 桌面小组件的共享快照层（T8，只展示「正在播放 + 接下来」）。
//
//  为什么是文件快照而不是 UserDefaults：macOS 小组件扩展是沙盒进程，主 App 是非沙盒，
//  两者唯一可靠的共享面是 App Group 容器（entitlements 里已有 B6FA37AYT5.dsqcommon）。
//  快照落 JSON 文件、封面落一张降采样 JPEG —— 小组件只读文件，不解码大图。
//
//  本文件同时编进 TingFiMac（写侧）与 TingFiMacWidget（读侧）：模型 / 编解码 /
//  节流判定 / 队列截断只有这一份实现。
//

import Foundation

// MARK: - Widget 身份

/// 小组件 kind 的唯一真源（App 侧 reloadTimelines 与 Widget 配置共用）。
enum MacWidgetKind {
    static let player = "TingFiMacPlayerWidget"
}

// MARK: - 接下来的一首

/// 「接下来」列表的一行：只携带展示所需字段（标题 / 歌手 / 时长）。
struct MacWidgetUpNextItem: Codable, Equatable, Sendable {
    var title: String
    var artist: String
    var durationSeconds: Double?
    /// 队列里的稳定标识（小组件点行直接播放用）；旧快照无该字段解码为 nil（不可点）。
    var stableId: String?

    init(title: String, artist: String, durationSeconds: Double?, stableId: String? = nil) {
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.stableId = stableId
    }
}

// MARK: - 快照

/// 一次写入的完整展示快照。空态以 trackId 为空串表示，绝不保留上一首。
struct MacWidgetSnapshot: Codable, Equatable, Sendable {
    var trackId: String
    var title: String
    var artist: String
    var album: String?
    var durationSeconds: Double
    var positionSeconds: Double
    var isPlaying: Bool
    var updatedAt: Date
    var artworkFileName: String?
    /// App 写侧预渲染的封面毛玻璃底图文件名；旧快照无该字段 → nil（回调中性底，不失败）。
    var backdropFileName: String?
    var upNext: [MacWidgetUpNextItem]
    /// 当前曲目之后队列的**总**长度（用于「还有 N 首」）。
    var upNextTotalCount: Int

    init(
        trackId: String,
        title: String,
        artist: String,
        album: String?,
        durationSeconds: Double,
        positionSeconds: Double,
        isPlaying: Bool,
        updatedAt: Date,
        artworkFileName: String?,
        backdropFileName: String? = nil,
        upNext: [MacWidgetUpNextItem],
        upNextTotalCount: Int
    ) {
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.positionSeconds = positionSeconds
        self.isPlaying = isPlaying
        self.updatedAt = updatedAt
        self.artworkFileName = artworkFileName
        self.backdropFileName = backdropFileName
        self.upNext = upNext
        self.upNextTotalCount = upNextTotalCount
    }

    static let empty = MacWidgetSnapshot(
        trackId: "",
        title: "",
        artist: "",
        album: nil,
        durationSeconds: 0,
        positionSeconds: 0,
        isPlaying: false,
        updatedAt: .distantPast,
        artworkFileName: nil,
        upNext: [],
        upNextTotalCount: 0
    )

    var isEmpty: Bool { trackId.isEmpty }
}

// MARK: - 编解码

/// JSON 往返的唯一入口。读侧对任何异常（文件缺失 / 损坏 / 旧字段）都返回 nil，
/// 由调用方显示空态 —— 小组件不崩。
enum MacWidgetSnapshotCodec {
    static func encode(_ snapshot: MacWidgetSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    static func decode(_ data: Data) -> MacWidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MacWidgetSnapshot.self, from: data)
    }
}

// MARK: - 队列预览

/// 「接下来」的单一截断点：大尺寸最多 4 首，其余只报剩余数量。
enum MacWidgetQueuePreview {
    static let maxItems = 4

    /// 返回展示条目与「还有 N 首」的剩余数（N 已扣掉展示条数）。
    static func truncate(
        _ upcoming: [MacWidgetUpNextItem],
        totalCount: Int? = nil
    ) -> (items: [MacWidgetUpNextItem], remaining: Int) {
        let items = Array(upcoming.prefix(maxItems))
        let total = max(totalCount ?? upcoming.count, items.count)
        return (items, total - items.count)
    }
}

// MARK: - 进度

/// 静态快照 + 经过时间 → 当前进度（小组件不逐秒 tick，只在 timeline 刷新时重算）。
enum MacWidgetProgress {
    static func position(snapshot: MacWidgetSnapshot, at now: Date) -> Double {
        guard snapshot.durationSeconds > 0 else { return 0 }
        let base = max(0, min(snapshot.positionSeconds, snapshot.durationSeconds))
        guard snapshot.isPlaying else { return base }
        let elapsed = max(0, now.timeIntervalSince(snapshot.updatedAt))
        return min(snapshot.durationSeconds, base + elapsed)
    }
}

// MARK: - 写盘节流

/// 触发原因决定是否真的写盘：切歌 / 播放暂停 / 队列变化立即写，
/// 纯位置更新（seek 期间的重复调用）按最小间隔节流。
enum MacWidgetUpdateReason: String, Sendable {
    case trackChange
    case playPause
    case queueChange
    case position
}

struct MacWidgetWriteThrottle: Sendable {
    /// 位置类更新最小间隔（任务口径 2–5s）。
    static let positionMinimumInterval: TimeInterval = 3

    private(set) var lastWrite: Date?

    func shouldWrite(reason: MacWidgetUpdateReason, at now: Date) -> Bool {
        switch reason {
        case .trackChange, .playPause, .queueChange:
            return true
        case .position:
            guard let lastWrite else { return true }
            return now.timeIntervalSince(lastWrite) >= Self.positionMinimumInterval
        }
    }

    mutating func markWritten(at now: Date) {
        lastWrite = now
    }
}

// MARK: - 容器存储

/// App Group 容器内的读写入口。目录解析优先走 containerURL（沙盒扩展必然命中），
/// 非沙盒主 App 回落 ~/Library/Group Containers/<group>/TingFiWidget。
struct MacWidgetStore {
    /// 复用 macOS 侧既有 App Group（TingFiMac.entitlements / DSQSharedPaths 同值），
    /// 不再新建需要开发者门户登记的第二个 group。
    static let appGroupIdentifier = "B6FA37AYT5.dsqcommon"
    static let directoryName = "TingFiWidget"
    static let snapshotFileName = "now-playing.json"
    static let artworkFileName = "now-playing.jpg"
    static let backdropFileName = "now-playing-backdrop.jpg"

    let directory: URL

    var snapshotURL: URL { directory.appendingPathComponent(Self.snapshotFileName) }
    var artworkURL: URL { directory.appendingPathComponent(Self.artworkFileName) }
    var backdropURL: URL { directory.appendingPathComponent(Self.backdropFileName) }

    var hasArtwork: Bool {
        FileManager.default.fileExists(atPath: artworkURL.path)
    }

    var hasBackdrop: Bool {
        FileManager.default.fileExists(atPath: backdropURL.path)
    }

    /// 解析（并按需创建）共享目录；两端都拿不到就返回 nil（读侧 → 空态）。
    static func resolve(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> MacWidgetStore? {
        if let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            let directory = container.appendingPathComponent(directoryName, isDirectory: true)
            if (try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)) != nil {
                return MacWidgetStore(directory: directory)
            }
        }
        let fallback = homeDirectory
            .appendingPathComponent("Library/Group Containers/\(appGroupIdentifier)/\(directoryName)", isDirectory: true)
        if (try? fileManager.createDirectory(at: fallback, withIntermediateDirectories: true)) != nil {
            return MacWidgetStore(directory: fallback)
        }
        return nil
    }

    // MARK: 读（小组件侧）

    func loadSnapshot() -> MacWidgetSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return MacWidgetSnapshotCodec.decode(data)
    }

    func loadArtworkData() -> Data? {
        guard let data = try? Data(contentsOf: artworkURL), !data.isEmpty else { return nil }
        return data
    }

    func loadBackdropData() -> Data? {
        guard let data = try? Data(contentsOf: backdropURL), !data.isEmpty else { return nil }
        return data
    }

    // MARK: 写（App 侧）

    func save(_ snapshot: MacWidgetSnapshot) throws {
        try MacWidgetSnapshotCodec.encode(snapshot).write(to: snapshotURL, options: .atomic)
    }

    func writeArtwork(_ data: Data) throws {
        try data.write(to: artworkURL, options: .atomic)
    }

    func writeBackdrop(_ data: Data) throws {
        try data.write(to: backdropURL, options: .atomic)
    }

    func removeArtwork() {
        guard hasArtwork else { return }
        try? FileManager.default.removeItem(at: artworkURL)
    }

    func removeBackdrop() {
        guard hasBackdrop else { return }
        try? FileManager.default.removeItem(at: backdropURL)
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: snapshotURL)
        removeArtwork()
        removeBackdrop()
    }
}
