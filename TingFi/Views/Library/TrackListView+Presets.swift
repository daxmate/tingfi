//
//  TrackListView+Presets.swift
//  TingFi
//
//  B18 自定义排序方案在 iOS 曲库列表的接线：key 规则 + 应用方案。
//  应用只写状态与偏好，排序/筛选求值仍走既有 TrackSorting / TrackFiltering 链路。
//
// target: ios-only（TrackListView 分片）
//
import SwiftUI

extension TrackListView {
    /// 曲库按 listIdentifier 隔离方案；无 identifier = 共享库。
    var sortPresetKey: String {
        "sortPresetsV1_" + (listIdentifier ?? "library")
    }

    /// 应用方案：排序 → 持久化 → 准备上下文；筛选同理（无筛选则清空）。
    func applySortPreset(_ preset: TrackSortPreset) {
        guard let spec = preset.spec else {
            AppLog.warn(.ui, "Ignoring sort preset \(preset.name): unsupported field \(preset.fieldToken)")
            return
        }
        sortSpec = spec
        saveSortPreference()
        prepareSortContext(for: spec.field)
        filter = preset.filterSet
        saveFilterPreference()
        if filter?.isEmpty == false {
            prepareFilterOptions()
        }
    }
}
