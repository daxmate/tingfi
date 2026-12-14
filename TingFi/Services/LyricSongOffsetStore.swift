//
//  LyricSongOffsetStore.swift
//  TingFi
//
//  歌词**整首**偏移的唯一入口（双端共享）。
//
//  为什么需要：逐行偏移（LyricLineOffsetStore）只能救单行；对齐后整首还差几十~几百毫秒时
//  要整首挪。此前「对齐结果 sheet 的滑杆」写的是**设备**偏移（iOS = LyricOffsetStore 按输出
//  路由存 / Mac = DeleteSettings.lyricOffset 全局）——调一首歌会连累所有歌，这是要修的 bug。
//
//  语义（三条不变量）：
//   1. **按歌曲存**：键 = 本端曲目主键 stableId，与逐行偏移同键不同表，互不影响。
//   2. **独立于设备延迟**：绝不写 LyricOffsetStore / DeleteSettings.lyricOffset；
//      设备延迟校准（设置页，按输出路由）仍是独立的一层。
//   3. **三层叠加，顺序固定**：行生效起点 = 原起点 + 行偏移 + 整首偏移；
//      设备偏移仍在 lyricTime 处只减一次（LyricOffsetResolution.lyricTime）。
//      消费点必须「先 lineStore.adjustedLines，再 songStore.adjustedLines」。
//
//  持久化：与 LyricLineOffsetStore 同一套风格 —— 单个 Codable 文档塞进 UserDefaults
//  一个 key（version 用于未来降级；解码失败 / 版本过高回落空集，绝不崩）。
//
//  并发：全部可变状态在 `OSAllocatedUnfairLock` 里，类本身真 Sendable。
//  变更通知：写入后主线程广播 `.lyricSongOffsetDidChange`，object = trackKey（空串 = 全量清空）。
//
// target: 双端共享（iOS + TingFiMac）
//

import Foundation
import os
import SwiftUI

// MARK: - 持久化文档

/// 整首偏移的持久化文档（单个 UserDefaults blob）。
///
/// 形状：`tracks[trackKey] = 秒`。带 version 与曲目键 → 下批（T4）可直接编码进同步载荷。
struct LyricSongOffsetDocument: Codable, Equatable, Sendable {
    var version: Int
    /// 曲目键（stableId）→ 整首偏移秒（已量化）。
    var tracks: [String: TimeInterval]

    init(
        version: Int = LyricSongOffsetStore.currentVersion,
        tracks: [String: TimeInterval] = [:]
    ) {
        self.version = version
        self.tracks = tracks
    }
}

// MARK: - 解算层（纯函数：不碰 IO / 不加锁）

/// 整首偏移怎么落到行数组上（纯函数，可单测）。
enum LyricSongOffsetResolution {
    /// 整首偏移的 **UI 范围**（秒，正负对称）：对齐结果滑杆用。
    /// 存储层不按它夹紧（见 `quantize` 说明）；展示复用 LyricLineOffsetResolution.formatted。
    static let maximumMagnitude: TimeInterval = 5.0

    /// 量化到 0.1s 步进（**不夹幅度**）。
    ///
    /// 与逐行偏移不同：整首偏移的物理边界是「最早一行不早于 0」（见 `clamped`），
    /// 叠加已提交值后可能超过 ±5s；±5 只是滑杆 / 面板的范围常量 `maximumMagnitude`。
    /// 若在这里夹 ±5，会把「已提交 -3 再拖 -5」提前截成 -5，用户永远到不了实际可达的位置。
    static func quantize(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite else { return 0 }
        let step = LyricLineOffsetResolution.step
        return (raw / step).rounded() * step
    }

    /// 夹紧：负方向不把最早一行推到 0 之前（正方向原样返回）。
    ///
    /// 显示与提交都用这个值 —— 否则滑杆停在 -3.0s，实际只生效 -1.2s。
    static func clamped(_ offset: TimeInterval, lines: [LyricsLine]) -> TimeInterval {
        guard offset.isFinite else { return 0 }
        guard offset < 0 else { return offset }
        guard let earliest = earliestTimestamp(in: lines) else { return offset }
        return max(offset, -earliest)
    }

    /// 最早一行的时间戳（无时间戳行忽略；全无 → nil）。
    static func earliestTimestamp(in lines: [LyricsLine]) -> TimeInterval? {
        var earliest: TimeInterval?
        for line in lines {
            guard let ts = line.timestamp else { continue }
            if let current = earliest {
                earliest = min(current, ts)
            } else {
                earliest = ts
            }
        }
        return earliest
    }

    /// 把整首歌词整体平移（uniform shift；行序不变、行内逐字一起挪）。
    ///
    /// 空输入 / 零偏移 → 原样返回（零拷贝，消费点不重算）。
    static func adjustedLines(_ lines: [LyricsLine], offset: TimeInterval) -> [LyricsLine] {
        guard !lines.isEmpty else { return lines }
        guard offset.isFinite, offset != 0 else { return lines }
        let shift = clamped(offset, lines: lines)
        guard shift != 0 else { return lines }
        return lines.map { LyricLineOffsetResolution.shifted($0, by: shift) }
    }

    /// 展示文案：`+0.3s` / `-0.2s` / `-8.0s`。
    ///
    /// 不能直接委托 `LyricLineOffsetResolution.formatted`：它内部按行偏移的 ±5s 夹紧，
    /// 会把可达的 -8s 显示成 -5.0s（显示值与实际生效值不一致）。格式与它保持一致（一位小数）。
    static func formatted(_ offset: TimeInterval) -> String {
        let quantized = quantize(offset)
        guard quantized != 0 else { return "0.0s" }
        let sign = quantized > 0 ? "+" : ""
        return String(format: "\(sign)%.1fs", quantized)
    }
}

// MARK: - Store

/// 歌词整首偏移的**唯一入口**（读写 + 平移后的行数组 + 变更通知）。
///
/// 视图层经 `@Environment(\.lyricSongOffsetStore)` 取（默认值在非视图文件），
/// 不直接写 `.shared`（视图层直连单例棘轮）。
final class LyricSongOffsetStore: Sendable {
    /// 生产单例。
    static let shared = LyricSongOffsetStore()

    /// UserDefaults 落点（整个文档一个 blob）。
    static let storageKey = "LyricSongOffsets"
    /// 文档版本（高版本文件 = 旧 App 读到新数据 → 回落空集，不崩）。
    static let currentVersion = 1

    /// 受锁保护的全部可变状态（`OSAllocatedUnfairLock` 让类型本身真 Sendable）。
    private struct State: Sendable {
        var document: LyricSongOffsetDocument
    }

    /// 测试注入的 suite 名（nil = `.standard`）。
    private let suiteName: String?
    private let state: OSAllocatedUnfairLock<State>

    /// 当前落点（生产 = `.standard`；测试 = 独立 suite）。
    private var defaults: UserDefaults {
        guard let suiteName, let scoped = UserDefaults(suiteName: suiteName) else { return .standard }
        return scoped
    }

    /// - Parameter suiteName: 测试注入独立 suite 名（nil = `.standard`）。
    init(suiteName: String? = nil) {
        self.suiteName = suiteName
        let storage = suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        state = OSAllocatedUnfairLock(initialState: State(document: Self.loadDocument(from: storage)))
    }

    // MARK: - 读

    /// 某曲当前整首偏移（秒；无 = 0）。
    func offset(trackKey: String) -> TimeInterval {
        guard !trackKey.isEmpty else { return 0 }
        return state.withLock { $0.document.tracks[trackKey] ?? 0 }
    }

    /// 当前文档快照（测试 / 下批同步读用）。
    func documentSnapshot() -> LyricSongOffsetDocument {
        state.withLock { $0.document }
    }

    // MARK: - 写

    /// 设某曲整首偏移（量化到 0.1s、夹 ±5s；0 = 删掉该曲记录）。返回实际生效值。
    @discardableResult
    func setOffset(_ value: TimeInterval, trackKey: String) -> TimeInterval {
        // 唯一写入入口：量化后必须夹 ±5s（约定范围；quantize 本身不夹幅度，
        // 是为了让调用方能把「已提交值 + 增量」合成后再统一夹紧，避免显示与实际不一致）。
        let magnitude = LyricSongOffsetResolution.maximumMagnitude
        let quantized = min(max(LyricSongOffsetResolution.quantize(value), -magnitude), magnitude)
        guard !trackKey.isEmpty else { return 0 }
        state.withLock { locked in
            var tracks = locked.document.tracks
            if quantized == 0 {
                tracks.removeValue(forKey: trackKey)
            } else {
                tracks[trackKey] = quantized
            }
            locked.document.tracks = tracks
            Self.persist(locked.document, to: defaults)
        }
        postChange(trackKey: trackKey)
        return quantized
    }

    /// 在当前值上加减一步（UI 的 ±0.1 / ±0.5），返回实际生效值。
    @discardableResult
    func nudge(_ delta: TimeInterval, trackKey: String) -> TimeInterval {
        setOffset(offset(trackKey: trackKey) + delta, trackKey: trackKey)
    }

    /// 清掉某曲的整首偏移。
    func clear(trackKey: String) {
        guard !trackKey.isEmpty else { return }
        let removed = state.withLock { locked -> Bool in
            guard locked.document.tracks.removeValue(forKey: trackKey) != nil else { return false }
            Self.persist(locked.document, to: defaults)
            return true
        }
        guard removed else { return }
        postChange(trackKey: trackKey)
    }

    /// 清掉全部曲目的整首偏移。
    func resetAll() {
        let changed = state.withLock { locked -> Bool in
            guard !locked.document.tracks.isEmpty else { return false }
            locked.document.tracks = [:]
            Self.persist(locked.document, to: defaults)
            return true
        }
        guard changed else { return }
        postChange(trackKey: "")
    }

    // MARK: - 消费入口

    /// 按整首偏移平移后的行数组（消费点唯一取数入口之一；行偏移之后调用）。
    ///
    /// trackKey 为 nil / 该曲没有偏移 → 原样返回（零拷贝、零重算）。
    func adjustedLines(_ lines: [LyricsLine], trackKey: String?) -> [LyricsLine] {
        guard let trackKey, !trackKey.isEmpty, !lines.isEmpty else { return lines }
        let stored = offset(trackKey: trackKey)
        guard stored != 0 else { return lines }
        return LyricSongOffsetResolution.adjustedLines(lines, offset: stored)
    }

    // MARK: - 持久化

    private static func loadDocument(from defaults: UserDefaults) -> LyricSongOffsetDocument {
        guard let data = defaults.data(forKey: storageKey),
              let document = try? JSONDecoder().decode(LyricSongOffsetDocument.self, from: data),
              document.version <= currentVersion else {
            return LyricSongOffsetDocument()
        }
        return document
    }

    private static func persist(_ document: LyricSongOffsetDocument, to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(document) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // MARK: - 变更通知

    /// 写入生效后广播（主线程投递；object = trackKey，空串 = 全量清空）。
    private func postChange(trackKey: String) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .lyricSongOffsetDidChange, object: trackKey)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .lyricSongOffsetDidChange, object: trackKey)
            }
        }
    }
}

// MARK: - 环境注入

/// 视图层取 store 的入口（默认值只出现在本文件 —— 非视图文件，与 LyricLineOffsetStore 同款）。
private struct LyricSongOffsetStoreKey: EnvironmentKey {
    static let defaultValue = LyricSongOffsetStore.shared
}

extension EnvironmentValues {
    /// 歌词整首偏移 store（`@Environment(\.lyricSongOffsetStore)`）。
    var lyricSongOffsetStore: LyricSongOffsetStore {
        get { self[LyricSongOffsetStoreKey.self] }
        set { self[LyricSongOffsetStoreKey.self] = newValue }
    }
}
