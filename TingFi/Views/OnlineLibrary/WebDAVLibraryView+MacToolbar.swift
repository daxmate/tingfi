//
//  WebDAVLibraryView+MacToolbar.swift
//  TingFi
//
//  macOS 网络曲库浏览页的顶部工具条（2026-12-22）：定位当前播放 / 筛选 / 排序 / 列表·网格。
//  与本地 MacTrackListView.toolbarRow 同位置同风格；筛选与排序是 WebDAV 专用纯逻辑入口
//  （不改本地 TrackFilterSet / TrackSortSpec 语义）。
//

#if os(macOS)
    import SwiftUI

    extension WebDAVLibraryView {
        // MARK: - 工具条

        var macToolbarRow: some View {
            HStack(spacing: DesignTokens.space8) {
                Button {
                    locateActiveEntry()
                } label: {
                    MacTrackListToolbarLabel()
                }
                .buttonStyle(.borderless)
                .disabled(activeEntryID == nil)
                .help(Localized.locatePlayingTrack)

                Spacer()

                WebDAVEntryFilterMenu(filter: $filter, onEditName: beginFilterNameEdit)
                if !filter.isEmpty {
                    WebDAVFilterResultBadge(count: displayedEntries.count)
                }
                WebDAVEntrySortMenu(fieldRaw: $sortFieldRaw, directionRaw: $sortDirectionRaw)
                macViewModePicker
            }
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space4)
        }

        private var macViewModePicker: some View {
            Picker("", selection: $viewMode) {
                Image(systemName: "list.bullet")
                    .tag(WebDAVLibraryViewMode.list)
                    .accessibilityLabel(WebDAVStrings.viewList)
                Image(systemName: "square.grid.2x2")
                    .tag(WebDAVLibraryViewMode.grid)
                    .accessibilityLabel(WebDAVStrings.viewGrid)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }

        private func beginFilterNameEdit() {
            filterNameDraft = filter.nameContains
            showFilterNamePrompt = true
        }

        /// 当前播放曲目在本目录的 entry id（用于定位按钮禁用态）。
        var activeEntryID: String? {
            model.entries.first(where: isActiveEntry)?.id
        }

        /// 定位滚动目标行（显示行序；被筛掉 / 不在本目录 → nil）。
        var locateRow: Int? {
            guard let activeEntryID else { return nil }
            return displayedEntries.firstIndex { $0.id == activeEntryID }
        }

        func locateActiveEntry() {
            guard activeEntryID != nil, locateRow != nil else { return }
            if viewMode == .grid {
                // 网格没有「行」可定位 → 先切回列表（与本地专辑网格同口径）
                viewMode = .list
            }
            locateRequestID += 1
        }
    }

    // MARK: - 工具条子视图

    private struct WebDAVEntryFilterMenu: View {
        @Binding var filter: WebDAVEntryFilter
        let onEditName: () -> Void

        var body: some View {
            Menu {
                if !filter.isEmpty {
                    Button {
                        filter = WebDAVEntryFilter()
                    } label: {
                        Label("filter_clear".localized, systemImage: "xmark.circle")
                    }
                    Divider()
                }
                Button {
                    onEditName()
                } label: {
                    HStack {
                        Text(WebDAVStrings.filterNameTitle)
                        if !filter.nameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Menu {
                    kindOption(title: WebDAVStrings.filterTypeAll, kind: nil)
                    kindOption(title: WebDAVStrings.filterTypeAudio, kind: .audio)
                    kindOption(title: WebDAVStrings.filterTypeDirectory, kind: .directory)
                    kindOption(title: WebDAVStrings.filterTypeOther, kind: .other)
                } label: {
                    HStack {
                        Text(WebDAVStrings.filterTypeTitle)
                        if filter.kind != nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            } label: {
                MacActionLabel(
                    title: "filter".localized,
                    systemImage: filter.isEmpty
                        ? "line.3.horizontal.decrease.circle"
                        : "line.3.horizontal.decrease.circle.fill"
                )
                .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("filter".localized)
        }

        private func kindOption(title: String, kind: WebDAVEntryKind?) -> some View {
            Button {
                filter.kind = kind
            } label: {
                HStack {
                    Text(title)
                    if filter.kind == kind {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    private struct WebDAVEntrySortMenu: View {
        @Binding var fieldRaw: String
        @Binding var directionRaw: String

        private let fields: [WebDAVEntrySortField] = [.name, .size, .modifiedDate, .type]

        private var currentSpec: WebDAVEntrySortSpec {
            WebDAVEntrySortSpec(
                field: WebDAVEntrySortField(rawValue: fieldRaw) ?? .name,
                direction: WebDAVEntrySortDirection(rawValue: directionRaw) ?? .ascending
            )
        }

        var body: some View {
            Menu {
                ForEach(fields, id: \.self) { field in
                    Menu {
                        Button {
                            apply(field, .ascending)
                        } label: {
                            directionLabel(field, .ascending)
                        }
                        Button {
                            apply(field, .descending)
                        } label: {
                            directionLabel(field, .descending)
                        }
                    } label: {
                        HStack {
                            Text(title(for: field))
                            if currentSpec.field == field {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                MacActionLabel(title: "sort".localized, systemImage: "arrow.up.arrow.down")
                    .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("sort".localized)
        }

        private func title(for field: WebDAVEntrySortField) -> String {
            switch field {
            case .name: return WebDAVStrings.sortName
            case .size: return WebDAVStrings.sortSize
            case .modifiedDate: return WebDAVStrings.sortModified
            case .type: return WebDAVStrings.sortType
            }
        }

        private func directionLabel(_ field: WebDAVEntrySortField, _ direction: WebDAVEntrySortDirection) -> some View {
            HStack {
                Text(direction == .ascending ? "sort_ascending".localized : "sort_descending".localized)
                if currentSpec == WebDAVEntrySortSpec(field: field, direction: direction) {
                    Image(systemName: "checkmark")
                }
            }
        }

        private func apply(_ field: WebDAVEntrySortField, _ direction: WebDAVEntrySortDirection) {
            fieldRaw = field.rawValue
            directionRaw = direction.rawValue
        }
    }

    private struct WebDAVFilterResultBadge: View {
        let count: Int

        var body: some View {
            Text(WebDAVStrings.filterResultCountText(count: count))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .padding(.horizontal, DesignTokens.space8)
                .padding(.vertical, DesignTokens.space2)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
        }
    }

    enum WebDAVListMetrics {
        static let artworkSize: CGFloat = 28
        static let artworkCornerRadius: CGFloat = DesignTokens.radius4
        static let nameMinWidth: CGFloat = 220
        static let nameIdealWidth: CGFloat = 340
        static let sizeMinWidth: CGFloat = 72
        static let sizeIdealWidth: CGFloat = 88
        static let sizeMaxWidth: CGFloat = 110
        static let modifiedMinWidth: CGFloat = 120
        static let modifiedIdealWidth: CGFloat = 150
        static let modifiedMaxWidth: CGFloat = 190
        static let durationColumnWidth: CGFloat = 64
        static let gridMinWidth: CGFloat = 140
        static let gridEmptyMinHeight: CGFloat = 240
        static let filterSheetMinWidth: CGFloat = 320
    }
#endif
