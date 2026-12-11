//
//  PlaylistDetailScreen+Presets.swift
//  TingFi
//
//  B18 自定义排序方案在歌单详情页的接线：key 规则 + 应用方案。
//  歌单筛选是内存态（不持久化）——应用方案时只改内存，不写筛选偏好。
//
// target: ios-only（PlaylistDetailScreen 分片）
//
import SwiftUI

extension PlaylistDetailScreen {
    /// 每个歌单独立一套方案（manualOrder 只在歌单上下文有意义）。
    var sortPresetKey: String {
        "sortPresetsV1_playlist_\(playlist.id ?? 0)"
    }

    func applySortPreset(_ preset: TrackSortPreset) {
        guard let spec = preset.spec else {
            AppLog.warn(.ui, "Ignoring sort preset \(preset.name): unsupported field \(preset.fieldToken)")
            return
        }
        sortSpec = spec
        saveSortPreference()
        prepareSortContext(for: spec.field)
        filter = preset.filterSet
        if filter?.isEmpty == false {
            prepareFilterOptions()
        }
    }
}
