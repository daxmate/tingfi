import SwiftUI

//
//  MacTrackFilterMenu.swift
//  TingFiMac target only.
//
//  macOS 歌曲列表工具条的「筛选」菜单（与 MacTrackSortMenu 并列，2026-12-02 筛选补齐）。
//  结构：顶部「清除筛选」（仅激活时出现）→ 四字段子菜单，已选中的值逐条打勾。
//  多选语义：点击选项 = 切换该值；组内 OR、组间 AND 的判定在 TrackFiltering（视图不复制判定）。
//  偏好持久化由宿主统一做（macFilterPreference）。
//
//  onPrepare：菜单展开时按需加载上下文（播放次数 / 专辑年份），由宿主实现。
//

struct MacTrackFilterMenu: View {
    @Binding var filter: TrackFilterSet?
    let tracks: [Track]
    let context: TrackFilterContext
    let onChange: () -> Void
    let onPrepare: () -> Void

    var body: some View {
        Menu {
            Group {
                if let filter, !filter.isEmpty {
                    Button {
                        self.filter = nil
                        onChange()
                    } label: {
                        Label("filter_clear".localized, systemImage: "xmark.circle")
                    }
                    Divider()
                }
                ForEach(TrackFilterField.allCases, id: \.self) { field in
                    Menu {
                        ForEach(TrackFiltering.options(field: field, tracks: tracks, context: context)) { option in
                            Button {
                                toggle(field: field, value: option.value)
                            } label: {
                                HStack {
                                    Text(option.title)
                                    if filter?.contains(field: field, value: option.value) == true {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text(field.localizedTitle)
                            if filter?.contains(field: field) == true {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            .onAppear { onPrepare() }
        } label: {
            MacActionLabel(
                title: "filter".localized,
                systemImage: filter?.isEmpty ?? true
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
            .font(.callout)
            .simultaneousGesture(TapGesture().onEnded { onPrepare() })
        }
        .menuStyle(.borderlessButton)
        // 去掉系统下拉箭头（与排序菜单一致，2026-12-08）
        .menuIndicator(.hidden)
        .fixedSize()
        .help("filter".localized)
    }

    private func toggle(field: TrackFilterField, value: TrackFilterValue) {
        guard let item = TrackFilter(field: field, value: value) else { return }
        var updated = filter ?? TrackFilterSet()
        updated.toggle(item)
        filter = updated.isEmpty ? nil : updated
        onChange()
    }
}
