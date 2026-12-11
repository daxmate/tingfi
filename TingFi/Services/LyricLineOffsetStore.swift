//
//  LyricLineOffsetStore.swift
//  TingFi
//
//  歌词**逐行**时间偏移的唯一入口（双端共享）。
//
//  为什么需要：整首歌词已经有整体偏移（LyricOffsetStore 按输出路由 / DeleteSettings.lyricOffset），
//  但自动对齐（对轴）后仍会有个别行偏 0.3–1s —— 用户此前只能整首挪，救了一行就歪了别行。
//  本文件给「某一行」加一份独立的小偏移，**不改变整体偏移语义**，两者叠加生效。
//
//  语义（三条不变量）：
//   1. **独立存储**：行偏移只写本 store，绝不回写 LyricOffsetStore / DeleteSettings。
//   2. **叠加顺序无关**：某行在音频轴上的生效起唱时间 = 行.start + 行偏移 + 整体偏移。
//      播放侧仍按现状在时间轴减一次整体偏移（LyricOffsetResolution.lyricTime），
//      本 store 只把「行数组」平移后交给调用点 —— 两边各自只算自己那一份。
//   3. **行标识与行号解耦**：行键 = 归一化文本（去时间戳、trim、连续空白折叠）+ 同文本在本曲内的
//      出现序号。重新对齐 / 换源后行号会整体错位，纯行号做键会把偏移串到别的句子上。
//
//  曲目键：复用歌词库既有主键 = 本端歌曲 `stableId`（AlignedLyricsStore / LyricsManager /
//  LyricsSearchCache 三者落盘都用它）。跨端身份（content_hash）由同步层映射（T4），
//  本层只要求「可编码 + 带曲目键」。
//
//  持久化：与 DeleteSettings 同一套风格 —— 单个 Codable 文档塞进 UserDefaults 一个 key
//  （version 字段用于未来降级；解码失败 / 版本过高回落空集，绝不崩）。
//
//  并发：全部可变状态在 `OSAllocatedUnfairLock` 里，类本身真 Sendable（不用 @unchecked）。
//  变更通知：写入后主线程广播 `.lyricLineOffsetDidChange`，object = trackKey。
//
//  消费点（三处，全部经 `adjustedLines(_:trackKey:)` 取平移后的行）：
//   iOS 全屏歌词页（LyricsView*）、Mac 歌词面板（MacLyricsView+SyncedLyrics）、
//   CarPlay 播放页行判定（CarPlay+PlayerPage）。逐字高亮消费平移后的 charTimings。
//
// target: 双端共享（iOS + TingFiMac）
//

import Foundation
import os
import SwiftUI

// MARK: - 行标识

/// 一行歌词的稳定标识：归一化文本 + 同文本在本曲内的出现序号（0 起）。
///
/// 不用行号：重新对齐 / 换歌词源会让行号整体错位，偏移会串到别的句子上。
/// 不用纯文本：副歌同一句会重复出现，必须靠序号区分第几次。
struct LyricLineOffsetKey: Hashable, Sendable {
    /// 归一化文本（trim + 连续空白折叠；时间戳本就不在 `LyricsLine.text` 里）。
    let text: String
    /// 同文本在本曲内的出现序号（第 0 次、第 1 次 …）。
    let occurrence: Int

    /// 持久化字典键：序号前缀 + 分隔符 + 文本。
    ///
    /// 文本里可能出现任意字符，故用不可能出现在归一化文本里的 U+001F（单元分隔符）隔开；
    /// 读侧不解析该串（只用它做相等 / 字典键），改文本一定换键。
    var storageKey: String {
        "\(occurrence)\u{1F}\(text)"
    }
}

// MARK: - 持久化文档

/// 逐行偏移的持久化文档（单个 UserDefaults blob）。
///
/// 形状：`tracks[trackKey][lineKey] = 秒`。带 version 与曲目键 → 下批（T4）可直接编码进同步载荷。
struct LyricLineOffsetDocument: Codable, Equatable, Sendable {
    var version: Int
    /// 曲目键（stableId）→ 行键（`LyricLineOffsetKey.storageKey`）→ 偏移秒（已量化）。
    var tracks: [String: [String: TimeInterval]]

    init(version: Int = LyricLineOffsetStore.currentVersion, tracks: [String: [String: TimeInterval]] = [:]) {
        self.version = version
        self.tracks = tracks
    }
}

// MARK: - 解算层（纯函数：不碰 IO / 不加锁）

/// 行偏移怎么落到「生效起唱时间」与「逐字时间」上（纯函数，可单测）。
enum LyricLineOffsetResolution {
    /// 步进（秒）：UI 每次 ±0.1s。
    static let step: TimeInterval = 0.1
    /// 单行偏移上限（秒，正负对称）。
    static let maximumMagnitude: TimeInterval = 5.0

    /// 量化到 0.1s 步进，并夹在 ±5.0s。
    ///
    /// 取最近步进（不是截断）：反复 ±0.1 累积的浮点误差不会把 0.3 变成 0.2。
    static func quantize(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite else { return 0 }
        let snapped = (raw / step).rounded() * step
        return min(max(snapped, -maximumMagnitude), maximumMagnitude)
    }

    /// 归一化行文本：trim + 连续空白折叠为单个空格。
    static func normalizeText(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 整首歌词 → 每行的稳定标识（顺序与入参一致；同文本按出现顺序编号）。
    static func keys(for lines: [LyricsLine]) -> [LyricLineOffsetKey] {
        var seen: [String: Int] = [:]
        return lines.map { line in
            let text = normalizeText(line.text)
            let occurrence = seen[text, default: 0]
            seen[text] = occurrence + 1
            return LyricLineOffsetKey(text: text, occurrence: occurrence)
        }
    }

    /// 复合：某行在**音频轴**上的生效起唱时间 = 行起点 + 行偏移 + 整体偏移。
    ///
    /// 加法可交换 ⇒「先整体后行」与「先行后整体」结果相同（测试锁死）。
    /// 播放侧仍按现状把音频时间减一次整体偏移后再比行时间，故本函数只用于说明 / 单测。
    static func audioStartTime(
        lineStart: TimeInterval,
        lineOffset: TimeInterval,
        globalOffset: TimeInterval
    ) -> TimeInterval {
        lineStart + lineOffset + globalOffset
    }

    /// 把整首歌词按行偏移平移（保持行序不变式）。
    ///
    /// - 生效起点 = 原起点 + 该行偏移，然后依次夹紧：
    ///   ① 不早于上一行的生效起点（偏移不得把行改成乱序）；
    ///   ② 不晚于下一行的原起点（本行不得吞掉下一行的起点；下一行自己的偏移仍单独生效）；
    ///   ③ 不早于 0（负偏移把前奏行推成负时间时夹到 0）。
    /// - 逐字时间随**实际生效位移**平移（不是请求偏移）：被夹住的行，逐字也不会脱离行起点。
    /// - 无时间戳的行原样保留（行号 / 文本不变）。
    static func adjustedLines(_ lines: [LyricsLine], offsets: [String: TimeInterval]) -> [LyricsLine] {
        guard !lines.isEmpty else { return lines }
        guard !offsets.isEmpty else { return lines }

        let lineKeys = keys(for: lines)
        var result: [LyricsLine] = []
        result.reserveCapacity(lines.count)
        var previousStart: TimeInterval = -.greatestFiniteMagnitude

        for index in lines.indices {
            let line = lines[index]
            guard let base = line.timestamp else {
                result.append(line)
                continue
            }
            let requested = offsets[lineKeys[index].storageKey] ?? 0
            var adjusted = base + requested
            // ① 行序不变式（不早于上一行生效起点）
            adjusted = max(adjusted, previousStart)
            // ② 相邻边界（不越过下一行原起点）；若下一行已在前一行之前，退化为上一行起点
            if let next = nextTimestamp(after: index, in: lines) {
                adjusted = min(adjusted, max(next, previousStart))
            }
            // ③ 负时间夹紧
            adjusted = max(adjusted, 0)
            result.append(shifted(line, by: adjusted - base))
            previousStart = adjusted
        }
        return result
    }

    /// 单行平移（逐字时间一起挪；起点 / 逐字都不落到负时间）。
    static func shifted(_ line: LyricsLine, by delta: TimeInterval) -> LyricsLine {
        guard delta != 0 else { return line }
        let timings = line.charTimings?.map { timing in
            LyricCharTiming(start: max(0, timing.start + delta), end: max(0, timing.end + delta))
        }
        return LyricsLine(
            timestamp: line.timestamp.map { max(0, $0 + delta) },
            text: line.text,
            translation: line.translation,
            roman: line.roman,
            charTimings: timings
        )
    }

    /// 偏移的展示文案（UI 唯一实现）：`+0.3s` / `-0.2s` / `0.0s`。
    static func formatted(_ offset: TimeInterval) -> String {
        let quantized = quantize(offset)
        guard quantized != 0 else { return "0.0s" }
        let sign = quantized > 0 ? "+" : ""
        return String(format: "\(sign)%.1fs", quantized)
    }

    /// 下一行的时间戳（跳过无时间戳行；无 → nil）。
    private static func nextTimestamp(after index: Int, in lines: [LyricsLine]) -> TimeInterval? {
        guard index + 1 < lines.count else { return nil }
        for next in (index + 1) ..< lines.count {
            if let ts = lines[next].timestamp { return ts }
        }
        return nil
    }
}

// MARK: - Store

/// 歌词逐行偏移的**唯一入口**（读写 + 平移后的行数组 + 变更通知）。
///
/// 视图层经 `@Environment(\.lyricLineOffsetStore)` 取（组合根 / 默认值都指向 `shared`），
/// 不直接写 `.shared`（视图层直连单例棘轮）。
final class LyricLineOffsetStore: Sendable {
    /// 生产单例。
    static let shared = LyricLineOffsetStore()

    /// UserDefaults 落点（整个文档一个 blob，风格同 DeleteSettings）。
    static let storageKey = "LyricLineOffsets"
    /// 文档版本（高版本文件 = 旧 App 读到新数据 → 回落空集，不崩）。
    static let currentVersion = 1

    /// 受锁保护的全部可变状态（`OSAllocatedUnfairLock` 让类型本身真 Sendable）。
    private struct State: Sendable {
        var document: LyricLineOffsetDocument
    }

    /// 测试注入的 suite 名（nil = `.standard`）。
    ///
    /// 只存名字不存实例：`UserDefaults` 不是 Sendable，存成属性会让本类无法真 Sendable；
    /// 而 `UserDefaults(suiteName:)` 对同一 suite 返回同一实例，按需取没有额外成本。
    private let suiteName: String?
    private let state: OSAllocatedUnfairLock<State>

    /// 当前落点（生产 = `.standard`；测试 = 独立 suite，绝不写进本机真实偏好）。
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

    /// 某行当前偏移（秒；无 = 0）。
    func offset(trackKey: String, line: LyricLineOffsetKey) -> TimeInterval {
        offset(trackKey: trackKey, lineKey: line.storageKey)
    }

    /// 某行当前偏移（按已算好的 storageKey 查；批量循环用）。
    func offset(trackKey: String, lineKey: String) -> TimeInterval {
        state.withLock { $0.document.tracks[trackKey]?[lineKey] ?? 0 }
    }

    /// 某曲全部行偏移（`storageKey → 秒`）。
    func offsets(trackKey: String) -> [String: TimeInterval] {
        state.withLock { $0.document.tracks[trackKey] ?? [:] }
    }

    /// 当前文档快照（测试 / 下批同步读用）。
    func documentSnapshot() -> LyricLineOffsetDocument {
        state.withLock { $0.document }
    }

    // MARK: - 写

    /// 设某行偏移（量化到 0.1s、夹 ±5s；0 = 删掉该行记录）。返回实际生效值。
    @discardableResult
    func setOffset(_ value: TimeInterval, trackKey: String, line: LyricLineOffsetKey) -> TimeInterval {
        let quantized = LyricLineOffsetResolution.quantize(value)
        guard !trackKey.isEmpty, !line.storageKey.isEmpty else { return 0 }
        state.withLock { locked in
            var tracks = locked.document.tracks
            var lines = tracks[trackKey] ?? [:]
            if quantized == 0 {
                lines.removeValue(forKey: line.storageKey)
            } else {
                lines[line.storageKey] = quantized
            }
            if lines.isEmpty {
                tracks.removeValue(forKey: trackKey)
            } else {
                tracks[trackKey] = lines
            }
            locked.document.tracks = tracks
            Self.persist(locked.document, to: defaults)
        }
        postChange(trackKey: trackKey)
        return quantized
    }

    /// 在当前值上加减一步（UI 的 ±0.1 / ±0.5），返回实际生效值。
    @discardableResult
    func nudge(_ delta: TimeInterval, trackKey: String, line: LyricLineOffsetKey) -> TimeInterval {
        let current = offset(trackKey: trackKey, line: line)
        return setOffset(current + delta, trackKey: trackKey, line: line)
    }

    /// 清掉某曲的全部行偏移。
    func reset(trackKey: String) {
        guard !trackKey.isEmpty else { return }
        let removed = state.withLock { locked -> Bool in
            guard locked.document.tracks.removeValue(forKey: trackKey) != nil else { return false }
            Self.persist(locked.document, to: defaults)
            return true
        }
        guard removed else { return }
        postChange(trackKey: trackKey)
    }

    /// 清掉全部曲目的行偏移。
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

    // MARK: - 消费入口（三处消费点共用）

    /// 该曲的行标识（顺序与 `lines` 一致）。
    func lineKeys(for lines: [LyricsLine]) -> [LyricLineOffsetKey] {
        LyricLineOffsetResolution.keys(for: lines)
    }

    /// 按行偏移平移后的行数组（消费点唯一取数入口）。
    ///
    /// trackKey 为 nil / 该曲没有偏移 → 原样返回（零拷贝、零重算）。
    func adjustedLines(_ lines: [LyricsLine], trackKey: String?) -> [LyricsLine] {
        guard let trackKey, !trackKey.isEmpty, !lines.isEmpty else { return lines }
        let stored = offsets(trackKey: trackKey)
        guard !stored.isEmpty else { return lines }
        return LyricLineOffsetResolution.adjustedLines(lines, offsets: stored)
    }

    // MARK: - 持久化

    private static func loadDocument(from defaults: UserDefaults) -> LyricLineOffsetDocument {
        guard let data = defaults.data(forKey: storageKey),
              let document = try? JSONDecoder().decode(LyricLineOffsetDocument.self, from: data),
              document.version <= currentVersion else {
            return LyricLineOffsetDocument()
        }
        return document
    }

    private static func persist(_ document: LyricLineOffsetDocument, to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(document) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // MARK: - 变更通知

    /// 写入生效后广播（主线程投递；object = trackKey，空串 = 全量清空）。
    private func postChange(trackKey: String) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .lyricLineOffsetDidChange, object: trackKey)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .lyricLineOffsetDidChange, object: trackKey)
            }
        }
    }
}

// MARK: - 环境注入

/// 视图层取 store 的入口（默认值只出现在本文件 —— 非视图文件，
/// 与 TrackPlayCountsEnvironment 同款；视图因此不必直连 `.shared`）。
private struct LyricLineOffsetStoreKey: EnvironmentKey {
    static let defaultValue = LyricLineOffsetStore.shared
}

extension EnvironmentValues {
    /// 歌词逐行偏移 store（`@Environment(\\.lyricLineOffsetStore)`）。
    var lyricLineOffsetStore: LyricLineOffsetStore {
        get { self[LyricLineOffsetStoreKey.self] }
        set { self[LyricLineOffsetStoreKey.self] = newValue }
    }
}
