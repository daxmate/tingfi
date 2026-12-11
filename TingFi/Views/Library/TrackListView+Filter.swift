import SwiftUI

///
///  TrackListView+Filter.swift
///  TingFi
///
///  2026-12-02 从 TrackListView.swift 原样搬出（结构预算 ≤600 行；纯搬家，无逻辑变更）。
///  跨文件可见性：被搬出方法引用的存储属性 / 私有辅助方法由 private 放宽为 internal。
///

extension TrackListView {
    var filterContext: TrackFilterContext {
        TrackFilterContext(
            albumYearsById: albumYearSortCache,
            playCountsByStableId: playCountsByStableId
        )
    }

    /// 筛选偏好（曲库按 identifier 持久化；歌单由 PlaylistDetailScreen 内存态处理）。
    func loadFilterPreference() {
        guard let identifier = listIdentifier else { return }
        filter = TrackFilterPreference.loadOptional(key: "filterPreference_\(identifier)")
    }

    func saveFilterPreference() {
        guard let identifier = listIdentifier else { return }
        TrackFilterPreference.save(filter, key: "filterPreference_\(identifier)")
    }

    /// 菜单展开时按需准备筛选上下文（专辑年份 + 播放次数）。
    func prepareFilterOptions() {
        prepareSortContext(for: .year)
        loadPlayCounts()
    }

    func loadPlayCounts() {
        Task {
            let counts = await playCountsProvider.playCounts()
            playCountsByStableId = counts
        }
    }

    /// 筛选结果计数：nil = 无筛选；有筛选时含 0（0 首也要显示徽标）。
    var filterResultCount: Int? {
        filter?.isEmpty == false ? sortedTracks.count : nil
    }

    /// 多选筛选变化时按需准备上下文（年份 / 播放次数可同时选中）。
    func prepareFilterContextIfNeeded() {
        guard let filter, !filter.isEmpty else { return }
        if filter.contains(field: .year) {
            prepareSortContext(for: .year)
        }
        if filter.contains(field: .playCount) {
            loadPlayCounts()
        }
    }
}

/// 列表顶部筛选计数徽标（safeAreaInset：不改 List 结构）。
struct TrackFilterResultInset: ViewModifier {
    let count: Int?

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: DesignTokens.space0) {
            if let count {
                HStack {
                    Spacer()
                    TrackFilterResultBadge(count: count)
                }
                .padding(.horizontal, DesignTokens.space16)
                .padding(.vertical, DesignTokens.space4)
            }
        }
    }
}

extension View {
    func trackFilterResultInset(count: Int?) -> some View {
        modifier(TrackFilterResultInset(count: count))
    }
}
