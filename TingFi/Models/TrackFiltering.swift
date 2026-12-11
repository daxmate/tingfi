import Foundation

//
//  TrackFiltering.swift
//  TingFi
//
//  iOS 曲库 / iOS 歌单 / macOS 曲库共用的「筛选」模型（2026-12-02 筛选补齐第二批）。
//
//  设计约束：
//    - 多选（2026-12-10 拍板 A）：同一字段可同时选多个值；TrackFilterSet 是筛选状态的唯一载体。
//      判定语义 **组内 OR、组间 AND**：同字段的多个值命中任一即可；不同字段必须同时满足。
//    - 与排序叠加：先筛选，再排序（调用方组合 TrackFiltering.filtered + TrackSorting.sorted）。
//    - 求值纯函数、禁止查库：上下文（专辑年份 / 播放次数）由调用方批量加载后传入。
//    - format 派生复用 TrackSorting.formatDisplay(forPath:)，不写第二份。
//    - 偏好持久化用稳定字符串编码（storageValue），必须可往返；单值编码与旧存档逐字兼容。
//

// MARK: - 字段

/// 筛选字段（顺序 = 菜单展示顺序）。
enum TrackFilterField: String, CaseIterable, Codable, Sendable {
    case format
    case sampleRate
    case year
    case playCount

    var localizedTitle: String {
        switch self {
        case .format: return "filter_format".localized
        case .sampleRate: return "filter_sample_rate".localized
        case .year: return "smart_decades".localized
        case .playCount: return "filter_play_count".localized
        }
    }
}

// MARK: - 值

/// 单个筛选值。未知（无扩展名 / 采样率缺失 / 专辑年份缺失）统一用 .unknown。
enum TrackFilterValue: Hashable, Sendable {
    case format(String)
    case sampleRate(Int)
    case decade(String)
    case unknown
    case playCountNever
    case playCountAtLeast(Int)
}

// MARK: - 筛选

/// 单选筛选：字段 + 值。构造时校验并归一化（format 大写）。
struct TrackFilter: Hashable, Sendable {
    let field: TrackFilterField
    let value: TrackFilterValue

    init?(field: TrackFilterField, value: TrackFilterValue) {
        switch (field, value) {
        case let (.format, .format(raw)):
            let normalized = raw.uppercased()
            guard !normalized.isEmpty else { return nil }
            self.value = .format(normalized)
        case (.format, .unknown), (.sampleRate, .unknown), (.year, .unknown):
            self.value = .unknown
        case let (.sampleRate, .sampleRate(rate)):
            guard rate > 0 else { return nil }
            self.value = .sampleRate(rate)
        case let (.year, .decade(key)):
            guard SmartPlaylistStore.decadeBucketDefinitions.contains(where: { $0.key == key }) else { return nil }
            self.value = .decade(key)
        case (.playCount, .playCountNever):
            self.value = .playCountNever
        case let (.playCount, .playCountAtLeast(minimum)):
            guard minimum >= 1 else { return nil }
            self.value = .playCountAtLeast(minimum)
        default:
            return nil
        }
        self.field = field
    }

    /// UserDefaults 稳定编码：format:FLAC / sampleRate:44100 / year:unknown /
    /// year:2020s（年代桶 key）/ playCount:never / playCount:>=10。
    var storageValue: String {
        switch value {
        case let .format(raw): return "\(field.rawValue):\(raw)"
        case let .sampleRate(rate): return "sampleRate:\(rate)"
        case let .decade(key): return "year:\(key)"
        case .unknown: return "\(field.rawValue):unknown"
        case .playCountNever: return "playCount:never"
        case let .playCountAtLeast(minimum): return "playCount:>=\(minimum)"
        }
    }

    init?(storageValue: String) {
        let parts = storageValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        // 「decade:」仅为读取兼容的年代前缀，等价于 year 字段（写入始终用 year）。
        let fieldToken = String(parts[0])
        guard let field = TrackFilterField(rawValue: fieldToken == "decade" ? "year" : fieldToken) else { return nil }
        let raw = String(parts[1])
        switch field {
        case .format:
            if raw == "unknown" {
                self.init(field: .format, value: .unknown)
            } else {
                self.init(field: .format, value: .format(raw))
            }
        case .sampleRate:
            if raw == "unknown" {
                self.init(field: .sampleRate, value: .unknown)
            } else if let rate = Int(raw) {
                self.init(field: .sampleRate, value: .sampleRate(rate))
            } else {
                return nil
            }
        case .year:
            if raw == "unknown" {
                self.init(field: .year, value: .unknown)
            } else if let year = Int(raw) {
                // legacy「year:2018」按年代归一化；新值直接是桶 key（year:2020s）。
                self.init(field: .year, value: .decade(SmartPlaylistStore.decadeKey(ofYear: year)))
            } else {
                self.init(field: .year, value: .decade(raw))
            }
        case .playCount:
            if raw == "never" {
                self.init(field: .playCount, value: .playCountNever)
            } else if raw.hasPrefix(">="), let minimum = Int(raw.dropFirst(2)) {
                self.init(field: .playCount, value: .playCountAtLeast(minimum))
            } else {
                return nil
            }
        }
    }
}

// MARK: - 多选集合

/// 多选筛选集合（筛选状态的唯一载体）。
///
/// 判定语义（由 TrackFiltering 统一实现）：
///   - **组内 OR**：同一字段的多个值，命中任一即通过（如 FLAC 或 MP3）。
///   - **组间 AND**：不同字段的条件必须全部满足（如 FLAC 且 2020s）。
///
/// 持久化编码：各 TrackFilter.storageValue 以 `|` 拼接（token 字母表不含 `|`）。
/// **只有一项时编码与旧单选存档逐字相同** ⇒ 旧偏好直接读成单元素集合，不会静默清空。
struct TrackFilterSet: Hashable, Sendable {
    /// 选中的筛选值（保持首次选中顺序；同一 (field, value) 只保留一份）。
    private(set) var filters: [TrackFilter]

    init(_ filters: [TrackFilter] = []) {
        var seen = Set<String>()
        self.filters = filters.filter { seen.insert($0.storageValue).inserted }
    }

    var isEmpty: Bool { filters.isEmpty }

    func contains(_ filter: TrackFilter) -> Bool {
        filters.contains { $0.storageValue == filter.storageValue }
    }

    /// 某字段下是否选中了该值（菜单打勾用）。
    func contains(field: TrackFilterField, value: TrackFilterValue) -> Bool {
        filters.contains { $0.field == field && $0.value == value }
    }

    /// 某字段是否至少选中一项（字段子菜单打勾用）。
    func contains(field: TrackFilterField) -> Bool {
        filters.contains { $0.field == field }
    }

    /// 选中 ↔ 取消选中（菜单点击语义）。
    mutating func toggle(_ filter: TrackFilter) {
        if contains(filter) {
            remove(filter)
        } else {
            filters.append(filter)
        }
    }

    mutating func remove(_ filter: TrackFilter) {
        filters.removeAll { $0.storageValue == filter.storageValue }
    }

    /// 持久化编码（单元素 == 旧单选格式）。
    var storageValue: String {
        filters.map(\.storageValue).joined(separator: "|")
    }

    /// 读取：空串 / 全部 token 无法识别 → nil（无筛选）；单个坏 token 只丢弃该项。
    init?(storageValue raw: String) {
        let tokens = raw.split(separator: "|", omittingEmptySubsequences: true)
        let parsed = tokens.compactMap { TrackFilter(storageValue: String($0)) }
        guard !parsed.isEmpty else { return nil }
        self.init(parsed)
    }
}

// MARK: - 菜单选项

/// 一个可选的筛选值（菜单条目）+ 当前曲目里命中的数量。
struct TrackFilterOption: Identifiable, Equatable, Sendable {
    let value: TrackFilterValue
    let title: String
    let count: Int

    var id: String {
        switch value {
        case let .format(raw): return "format:\(raw)"
        case let .sampleRate(rate): return "sampleRate:\(rate)"
        case let .decade(key): return "year:\(key)"
        case .unknown: return "unknown"
        case .playCountNever: return "playCount:never"
        case let .playCountAtLeast(minimum): return "playCount:>=\(minimum)"
        }
    }
}

// MARK: - 上下文

/// 筛选上下文：调用方一次性批量加载（禁止在求值里查库）；缺省 = 未知 / 0。
struct TrackFilterContext: Equatable, Sendable {
    var albumYearsById: [Int64: Int] = [:]
    var playCountsByStableId: [String: Int] = [:]
}

// MARK: - 持久化

/// 筛选偏好读写（UserDefaults）：nil = 无筛选（写空串）。命名对齐 TrackSortPreference。
///
/// **版本兼容**：旧存档是单值编码（如 `format:FLAC`），读取时按多选编码解析 ⇒
/// 单 token = 单元素集合，直接可用；写回时多选以 `|` 连接。与排序偏好各自独立 key，互不覆盖。
enum TrackFilterPreference {
    static let macKey = "macFilterPreference"

    static func loadOptional(key: String, defaults: UserDefaults = .standard) -> TrackFilterSet? {
        guard let raw = defaults.string(forKey: key), !raw.isEmpty else { return nil }
        return TrackFilterSet(storageValue: raw)
    }

    static func save(_ filters: TrackFilterSet?, key: String, defaults: UserDefaults = .standard) {
        let normalized = (filters?.isEmpty ?? true) ? nil : filters
        defaults.set(normalized?.storageValue ?? "", forKey: key)
    }
}

// MARK: - 求值

enum TrackFiltering {
    /// 纯函数：先筛选（不改顺序）。filters 为空/nil 原样返回。
    static func filtered(_ tracks: [Track], filters: TrackFilterSet?, context: TrackFilterContext) -> [Track] {
        guard let filters, !filters.isEmpty else { return tracks }
        return tracks.filter { matches($0, filters: filters, context: context) }
    }

    /// 单值便捷入口（原单选 API）：内部转单元素集合，判定只有多选一份实现。
    static func filtered(_ tracks: [Track], filter: TrackFilter?, context: TrackFilterContext) -> [Track] {
        guard let filter else { return tracks }
        return filtered(tracks, filters: TrackFilterSet([filter]), context: context)
    }

    /// 多选求值入口：**组内 OR、组间 AND**；nil/空集恒 true。
    static func matches(_ track: Track, filters: TrackFilterSet?, context: TrackFilterContext) -> Bool {
        guard let filters, !filters.isEmpty else { return true }
        for field in TrackFilterField.allCases {
            let group = filters.filters.filter { $0.field == field }
            guard !group.isEmpty else { continue }
            guard group.contains(where: { matches(track, filter: $0, context: context) }) else { return false }
        }
        return true
    }

    /// 单值便捷入口（原单选 API）：内部转单元素集合。
    static func matches(_ track: Track, filter: TrackFilter?, context: TrackFilterContext) -> Bool {
        guard let filter else { return true }
        return matches(track, filters: TrackFilterSet([filter]), context: context)
    }

    /// 单条筛选判定（字段 + 值）：只被多选入口按组调用。
    static func matches(_ track: Track, filter: TrackFilter, context: TrackFilterContext) -> Bool {
        switch filter.value {
        case let .format(expected):
            guard filter.field == .format else { return false }
            return TrackSorting.formatDisplay(forPath: track.path)?.uppercased() == expected.uppercased()
        case let .sampleRate(expected):
            guard filter.field == .sampleRate else { return false }
            return track.sampleRate == expected
        case let .decade(expected):
            guard filter.field == .year else { return false }
            let key = SmartPlaylistStore.decadeKey(ofYear: albumYear(for: track, context: context))
            return key == expected
        case .unknown:
            switch filter.field {
            case .format: return TrackSorting.formatDisplay(forPath: track.path) == nil
            case .sampleRate: return track.sampleRate == nil
            case .year: return SmartPlaylistStore.decadeKey(ofYear: albumYear(for: track, context: context)) == "unknown"
            case .playCount: return playCount(for: track, context: context) == 0
            }
        case .playCountNever:
            guard filter.field == .playCount else { return false }
            return playCount(for: track, context: context) == 0
        case let .playCountAtLeast(minimum):
            guard filter.field == .playCount else { return false }
            return playCount(for: track, context: context) >= minimum
        }
    }

    /// 菜单选项：只列当前曲目里真实存在的值。
    /// 顺序：format 字母升序、sampleRate 数值降序、year 年代桶由新到旧、playCount 固定桶序；未知最末。
    static func options(
        field: TrackFilterField,
        tracks: [Track],
        context: TrackFilterContext
    ) -> [TrackFilterOption] {
        switch field {
        case .format:
            var counts: [String: Int] = [:]
            var unknownCount = 0
            for track in tracks {
                if let format = TrackSorting.formatDisplay(forPath: track.path) {
                    counts[format, default: 0] += 1
                } else {
                    unknownCount += 1
                }
            }
            var options = counts
                .map { TrackFilterOption(value: .format($0.key), title: $0.key, count: $0.value) }
                .sorted { $0.title < $1.title }
            if unknownCount > 0 {
                options.append(TrackFilterOption(value: .unknown, title: "filter_unknown".localized, count: unknownCount))
            }
            return options
        case .sampleRate:
            var counts: [Int: Int] = [:]
            var unknownCount = 0
            for track in tracks {
                if let rate = track.sampleRate {
                    counts[rate, default: 0] += 1
                } else {
                    unknownCount += 1
                }
            }
            var options = counts
                .sorted { $0.key > $1.key }
                .map { TrackFilterOption(value: .sampleRate($0.key), title: sampleRateTitle($0.key), count: $0.value) }
            if unknownCount > 0 {
                options.append(TrackFilterOption(value: .unknown, title: "filter_unknown".localized, count: unknownCount))
            }
            return options
        case .year:
            var counts: [String: Int] = [:]
            for track in tracks {
                let key = SmartPlaylistStore.decadeKey(ofYear: albumYear(for: track, context: context))
                counts[key, default: 0] += 1
            }
            // 桶定义由旧到新，菜单按新到旧展示；unknown 桶（无年份）有量时排最末。
            var options: [TrackFilterOption] = []
            for bucket in SmartPlaylistStore.decadeBucketDefinitions.reversed() where bucket.key != "unknown" {
                guard let count = counts[bucket.key], count > 0 else { continue }
                options.append(TrackFilterOption(value: .decade(bucket.key), title: bucket.label, count: count))
            }
            if let unknownCount = counts["unknown"], unknownCount > 0 {
                options.append(TrackFilterOption(value: .unknown, title: "filter_unknown".localized, count: unknownCount))
            }
            return options
        case .playCount:
            let counts = tracks.map { playCount(for: $0, context: context) }
            var options: [TrackFilterOption] = []
            let neverCount = counts.filter { $0 == 0 }.count
            let atLeast1 = counts.filter { $0 >= 1 }.count
            let atLeast10 = counts.filter { $0 >= 10 }.count
            let atLeast50 = counts.filter { $0 >= 50 }.count
            if neverCount > 0 {
                options.append(TrackFilterOption(
                    value: .playCountNever,
                    title: "filter_play_count_never".localized,
                    count: neverCount
                ))
            }
            if atLeast1 > 0 {
                options.append(TrackFilterOption(
                    value: .playCountAtLeast(1),
                    title: playCountAtLeastTitle(1),
                    count: atLeast1
                ))
            }
            if atLeast10 > 0 {
                options.append(TrackFilterOption(
                    value: .playCountAtLeast(10),
                    title: playCountAtLeastTitle(10),
                    count: atLeast10
                ))
            }
            if atLeast50 > 0 {
                options.append(TrackFilterOption(
                    value: .playCountAtLeast(50),
                    title: playCountAtLeastTitle(50),
                    count: atLeast50
                ))
            }
            return options
        }
    }

    /// 采样率展示：44100 → 44.1 kHz，48000 → 48 kHz。
    static func sampleRateTitle(_ rate: Int) -> String {
        if rate % 1000 == 0 { return "\(rate / 1000) kHz" }
        return String(format: "%.1f kHz", Double(rate) / 1000)
    }

    private static func playCountAtLeastTitle(_ minimum: Int) -> String {
        "filter_play_count_at_least".localized(with: minimum)
    }

    private static func albumYear(for track: Track, context: TrackFilterContext) -> Int? {
        guard let albumId = track.albumId else { return nil }
        return context.albumYearsById[albumId]
    }

    private static func playCount(for track: Track, context: TrackFilterContext) -> Int {
        context.playCountsByStableId[track.stableId] ?? 0
    }
}
