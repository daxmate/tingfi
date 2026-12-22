//
//  SMBLibraryView+MacToolbar.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-3 · macOS 浏览页顶部工具条（2026-12-22）：
//  定位当前播放 / 筛选 / 排序 / 列表·网格。与 WebDAVLibraryView+MacToolbar 同位置同风格；
//  筛选 / 排序复用 RemoteEntryListModel 共享纯逻辑（目录恒优先、未知值恒末尾）。
//
//  TingFiMac 专属；iOS 分支不编译（文件整体 #if os(macOS)）。
//

#if os(macOS)
    import SwiftUI

    extension SMBLibraryView {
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
                .help(SMBStrings.locatePlayingTrack)

                Spacer()

                SMBEntryFilterMenu(filter: $filter, onEditName: beginFilterNameEdit)
                if !filter.isEmpty {
                    SMBFilterResultBadge(count: displayedEntries.count)
                }
                SMBEntrySortMenu(fieldRaw: $sortFieldRaw, directionRaw: $sortDirectionRaw)
                smbViewModePicker
            }
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space4)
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

    private struct SMBEntryFilterMenu: View {
        @Binding var filter: RemoteEntryFilter
        let onEditName: () -> Void

        var body: some View {
            Menu {
                if !filter.isEmpty {
                    Button {
                        filter = RemoteEntryFilter()
                    } label: {
                        Label(SMBStrings.filterClear, systemImage: "xmark.circle")
                    }
                    Divider()
                }
                Button {
                    onEditName()
                } label: {
                    HStack {
                        Text(SMBStrings.filterNameTitle)
                        if !filter.nameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Menu {
                    kindOption(title: SMBStrings.filterTypeAll, kind: nil)
                    kindOption(title: SMBStrings.filterTypeAudio, kind: .audio)
                    kindOption(title: SMBStrings.filterTypeDirectory, kind: .directory)
                    kindOption(title: SMBStrings.filterTypeOther, kind: .other)
                } label: {
                    HStack {
                        Text(SMBStrings.filterTypeTitle)
                        if filter.kind != nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            } label: {
                MacActionLabel(
                    title: SMBStrings.filterMenu,
                    systemImage: filter.isEmpty
                        ? "line.3.horizontal.decrease.circle"
                        : "line.3.horizontal.decrease.circle.fill"
                )
                .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(SMBStrings.filterMenu)
        }

        private func kindOption(title: String, kind: RemoteEntryKind?) -> some View {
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

    private struct SMBEntrySortMenu: View {
        @Binding var fieldRaw: String
        @Binding var directionRaw: String

        private let fields: [RemoteEntrySortField] = [.name, .size, .modifiedDate, .type]

        private var currentSpec: RemoteEntrySortSpec {
            RemoteEntrySortSpec(
                field: RemoteEntrySortField(rawValue: fieldRaw) ?? .name,
                direction: RemoteEntrySortDirection(rawValue: directionRaw) ?? .ascending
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
                MacActionLabel(title: SMBStrings.sortMenu, systemImage: "arrow.up.arrow.down")
                    .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(SMBStrings.sortMenu)
        }

        private func title(for field: RemoteEntrySortField) -> String {
            switch field {
            case .name: return SMBStrings.sortName
            case .size: return SMBStrings.sortSize
            case .modifiedDate: return SMBStrings.sortModified
            case .type: return SMBStrings.sortType
            }
        }

        private func directionLabel(_ field: RemoteEntrySortField, _ direction: RemoteEntrySortDirection) -> some View {
            HStack {
                Text(direction == .ascending ? SMBStrings.sortAscending : SMBStrings.sortDescending)
                if currentSpec == RemoteEntrySortSpec(field: field, direction: direction) {
                    Image(systemName: "checkmark")
                }
            }
        }

        private func apply(_ field: RemoteEntrySortField, _ direction: RemoteEntrySortDirection) {
            fieldRaw = field.rawValue
            directionRaw = direction.rawValue
        }
    }

    private struct SMBFilterResultBadge: View {
        let count: Int

        var body: some View {
            Text(SMBStrings.filterResultCountText(count: count))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .padding(.horizontal, DesignTokens.space8)
                .padding(.vertical, DesignTokens.space2)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
        }
    }
#endif
