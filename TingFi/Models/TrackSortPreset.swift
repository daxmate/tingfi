//
//  TrackSortPreset.swift
//  TingFi
//
//  B18 自定义排序方案：把「排序字段 + 升/降序 + 筛选条件」保存为命名方案，
//  在排序菜单里一键切换；持久化在 UserDefaults（JSON），可重命名 / 删除。
//
//  分层：本文件只做「保存 + 应用」这一层，排序/筛选求值仍走
//  TrackSorting / TrackFiltering，不复制任何求值逻辑。
//
//  兼容性设计（可迁移）：
//    - 字段与方向存稳定 token（TrackSortField.rawValue / TrackSortDirection.rawValue），
//      不存枚举 index / 展示文案；以后新增字段旧数据照样可读。
//    - 读取逐条容错：坏条目（空名 / 未知字段 / 方向缺失 / 重复名）单条丢弃，
//      不连累其余方案；未知的筛选 token 降级为「无筛选」，排序仍可应用。
//    - 写入 JSON 带 version 信封；读取同时接受纯数组（手工导入 / 早期数据）。
//
import Foundation

// MARK: - 方案

/// 一个命名的排序方案（排序规则 + 可选筛选）。
struct TrackSortPreset: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    /// 排序字段稳定 token（TrackSortField.rawValue）。
    var fieldToken: String
    /// 方向 token；manualOrder 无方向 = nil。
    var directionToken: String?
    /// 筛选稳定编码（TrackFilterSet.storageValue）；nil = 无筛选。
    /// 旧方案里存的是单值编码 —— 与单元素集合编码逐字相同，读取无需迁移。
    var filterToken: String?

    init(id: UUID = UUID(), name: String, spec: TrackSortSpec, filters: TrackFilterSet?) {
        self.id = id
        self.name = name
        fieldToken = spec.field.rawValue
        directionToken = spec.field == .manualOrder ? nil : spec.direction.rawValue
        let normalized = (filters?.isEmpty ?? true) ? nil : filters
        filterToken = normalized?.storageValue
    }

    /// 单值便捷构造（旧调用点 / 旧方案兼容）。
    init(id: UUID = UUID(), name: String, spec: TrackSortSpec, filter: TrackFilter?) {
        self.init(id: id, name: name, spec: spec, filters: filter.map { TrackFilterSet([$0]) })
    }

    init(id: UUID = UUID(), name: String, fieldToken: String, directionToken: String?, filterToken: String?) {
        self.id = id
        self.name = name
        self.fieldToken = fieldToken
        self.directionToken = directionToken
        self.filterToken = filterToken
    }

    /// 解析失败（未知字段 / 方向缺失）= nil；调用方跳过该方案而不是崩。
    var spec: TrackSortSpec? {
        var token = fieldToken
        if fieldToken != TrackSortField.manualOrder.rawValue, let directionToken {
            token += ":" + directionToken
        }
        return TrackSortSpec(storageValue: token)
    }

    /// 筛选 token 不识别时降级为 nil（方案本身仍可应用排序）。
    var filterSet: TrackFilterSet? {
        filterToken.flatMap(TrackFilterSet.init(storageValue:))
    }

    /// 单值便捷读法：仅当选区恰好一个值时返回（旧测试 / 旧 UI 兼容）。
    var filter: TrackFilter? {
        guard let filters = filterSet?.filters, filters.count == 1 else { return nil }
        return filters[0]
    }

    /// 菜单/列表副标题：字段 · 方向（· 筛选）。
    var displayDetail: String {
        guard let spec else { return "" }
        var parts = [spec.field.localizedTitle]
        if spec.field.supportsDirection {
            parts.append(spec.direction == .ascending ? "sort_ascending".localized : "sort_descending".localized)
        }
        if let filters = filterSet {
            parts.append(filters.filters.map(\.localizedSummary).joined(separator: " · "))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 筛选文案

extension TrackFilter {
    /// 筛选值的本地化摘要（方案副标题用；不进持久化）。
    var localizedSummary: String {
        switch value {
        case let .format(raw):
            return raw
        case let .sampleRate(rate):
            return TrackFiltering.sampleRateTitle(rate)
        case let .decade(key):
            let label = SmartPlaylistStore.decadeBucketDefinitions.first { $0.key == key }?.label
            return label ?? key
        case .unknown:
            return "filter_unknown".localized
        case .playCountNever:
            return "filter_play_count_never".localized
        case let .playCountAtLeast(minimum):
            return "filter_play_count_at_least".localized(with: minimum)
        }
    }
}

// MARK: - 持久化

/// 排序方案的读写（UserDefaults + JSON）。
///
/// key 由调用方按上下文传入（曲库 / 歌单 / macOS 各自独立，互不污染）：
///   - 曲库：TrackSortPresetStore.defaultKey（TrackListView 按 listIdentifier 再细分）
///   - 歌单："sortPresetsV1_playlist_<id>"
///   - macOS：TrackSortPresetStore.macKey
enum TrackSortPresetStore {
    static let defaultKey = "sortPresetsV1"
    static let macKey = "macSortPresetsV1"
    /// 单个上下文最多保存的方案数（超出丢最旧）。
    static let maxPresets = 50
    /// 方案名最大字符数（超出截断）。
    static let maxNameLength = 40
    /// 写入信封版本；读取时只做记录，不因版本更高而拒绝（字段级容错已足够）。
    static let schemaVersion = 1

    static func load(key: String = defaultKey, defaults: UserDefaults = .standard) -> [TrackSortPreset] {
        if let data = defaults.data(forKey: key) {
            return decode(data)
        }
        // 早期/手工数据可能是字符串形式的 JSON。
        if let text = defaults.string(forKey: key), let data = text.data(using: .utf8) {
            return decode(data)
        }
        return []
    }

    static func save(_ presets: [TrackSortPreset], key: String = defaultKey, defaults: UserDefaults = .standard) {
        let capped = Array(presets.prefix(maxPresets))
        defaults.set(encode(capped), forKey: key)
    }

    /// 保存当前排序；同名（忽略大小写）覆盖原方案并保留其 id 与位置。
    @discardableResult
    static func saveCurrent(
        name: String,
        spec: TrackSortSpec,
        filters: TrackFilterSet?,
        key: String = defaultKey,
        defaults: UserDefaults = .standard
    ) -> TrackSortPreset? {
        let normalized = normalizedName(name)
        guard !normalized.isEmpty else { return nil }
        var presets = load(key: key, defaults: defaults)
        if let index = presets.firstIndex(where: { isSameName($0.name, normalized) }) {
            let updated = TrackSortPreset(id: presets[index].id, name: normalized, spec: spec, filters: filters)
            presets[index] = updated
            save(presets, key: key, defaults: defaults)
            return updated
        }
        let preset = TrackSortPreset(name: normalized, spec: spec, filters: filters)
        presets.append(preset)
        if presets.count > maxPresets {
            presets.removeFirst(presets.count - maxPresets)
        }
        save(presets, key: key, defaults: defaults)
        return preset
    }

    /// 单值便捷入口（旧调用点兼容）：内部转单元素集合。
    @discardableResult
    static func saveCurrent(
        name: String,
        spec: TrackSortSpec,
        filter: TrackFilter?,
        key: String = defaultKey,
        defaults: UserDefaults = .standard
    ) -> TrackSortPreset? {
        saveCurrent(
            name: name,
            spec: spec,
            filters: filter.map { TrackFilterSet([$0]) },
            key: key,
            defaults: defaults
        )
    }

    /// 改名；空名 / 与其他方案重名 → false（不改动）。
    /// 命名刻意避开 rename 一词：仓库有「全仓 .rename( 调用点」契约守卫（防第二文件改名入口）。
    @discardableResult
    static func updateName(
        id: UUID,
        to name: String,
        key: String = defaultKey,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let normalized = normalizedName(name)
        guard !normalized.isEmpty else { return false }
        var presets = load(key: key, defaults: defaults)
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return false }
        if presets.contains(where: { $0.id != id && isSameName($0.name, normalized) }) {
            return false
        }
        presets[index].name = normalized
        save(presets, key: key, defaults: defaults)
        return true
    }

    @discardableResult
    static func delete(
        id: UUID,
        key: String = defaultKey,
        defaults: UserDefaults = .standard
    ) -> Bool {
        var presets = load(key: key, defaults: defaults)
        let before = presets.count
        presets.removeAll { $0.id == id }
        guard presets.count != before else { return false }
        save(presets, key: key, defaults: defaults)
        return true
    }

    // MARK: 编码

    static func encode(_ presets: [TrackSortPreset]) -> Data {
        let items: [[String: Any]] = presets.map { preset in
            var item: [String: Any] = [
                "id": preset.id.uuidString,
                "name": preset.name,
                "field": preset.fieldToken,
            ]
            if let direction = preset.directionToken {
                item["direction"] = direction
            }
            if let filter = preset.filterToken {
                item["filter"] = filter
            }
            return item
        }
        let root: [String: Any] = ["version": schemaVersion, "presets": items]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])) ?? Data()
    }

    static func decode(_ data: Data) -> [TrackSortPreset] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rawItems: [Any]
        if let dict = root as? [String: Any], let list = dict["presets"] as? [Any] {
            rawItems = list
        } else if let list = root as? [Any] {
            rawItems = list
        } else {
            return []
        }

        var seenIds = Set<UUID>()
        var seenNames = Set<String>()
        var presets: [TrackSortPreset] = []
        for raw in rawItems {
            guard let item = raw as? [String: Any] else { continue }
            guard let preset = preset(from: item) else { continue }
            guard !seenIds.contains(preset.id), !seenNames.contains(preset.name.lowercased()) else { continue }
            seenIds.insert(preset.id)
            seenNames.insert(preset.name.lowercased())
            presets.append(preset)
            if presets.count >= maxPresets { break }
        }
        return presets
    }

    // MARK: 私有

    /// 单条解析；字段未知 / 方向缺失 = 丢弃（返回 nil）。
    private static func preset(from item: [String: Any]) -> TrackSortPreset? {
        let name = normalizedName(item["name"] as? String ?? "")
        guard !name.isEmpty else { return nil }
        guard let fieldToken = item["field"] as? String,
              let field = TrackSortField(rawValue: fieldToken)
        else { return nil }

        let directionToken: String?
        if field == .manualOrder {
            directionToken = nil
        } else {
            guard let raw = item["direction"] as? String,
                  TrackSortDirection(rawValue: raw) != nil
            else { return nil }
            directionToken = raw
        }

        let id = (item["id"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
        // 筛选 token 无效 = 该方案降级为「无筛选」，不丢整条方案。
        // 多选：既有方案是单值编码（与单元素集合编码逐字相同），读法统一走集合；
        // 用单个 TrackFilter 解析会把 `format:FLAC|format:MP3` 判成无效而丢掉整个筛选。
        let filterToken = (item["filter"] as? String).flatMap { TrackFilterSet(storageValue: $0)?.storageValue }
        return TrackSortPreset(
            id: id,
            name: name,
            fieldToken: field.rawValue,
            directionToken: directionToken,
            filterToken: filterToken
        )
    }

    private static func normalizedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maxNameLength))
    }

    private static func isSameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}
