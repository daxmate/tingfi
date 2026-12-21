//
//  TrackSortPresetUI.swift
//  TingFi
//
//  B18 自定义排序方案 UI（iOS 排序菜单 + macOS 排序菜单共用）：
//    - TrackSortPresetMenuContent：菜单条目（已存方案 / 保存当前 / 管理）
//    - TrackSortPresetSheet：保存当前（命名）+ 管理（改名 / 删除）
//    - TrackSortPresetHostState：宿主持有的状态（方案列表 + 弹层），逻辑薄封装 Store
//    - trackSortPresetSupport 修饰符：宿主一行接入（加载 + 弹层）
//
//  视图层不新增任何 .shared 单例（棘轮）：只读写 TrackSortPresetStore（值类型 API）。
//
import SwiftUI

// MARK: - 宿主状态

enum TrackSortPresetSheetMode: String, Identifiable {
    case save
    case manage

    var id: String { rawValue }
}

/// 宿主（曲库 / 歌单 / macOS 列表）持有的方案状态；弹层与持久化都从这里走。
struct TrackSortPresetHostState {
    private(set) var presets: [TrackSortPreset] = []
    private(set) var key = TrackSortPresetStore.defaultKey
    /// 当前弹层（保存 / 管理）；由菜单条目置位，弹层关闭后置 nil。
    var sheet: TrackSortPresetSheetMode?

    mutating func reload(key newKey: String) {
        key = newKey
        presets = TrackSortPresetStore.load(key: newKey)
    }

    mutating func present(_ mode: TrackSortPresetSheetMode) {
        sheet = mode
    }

    mutating func saveCurrent(name: String, spec: TrackSortSpec, filters: TrackFilterSet?) {
        TrackSortPresetStore.saveCurrent(name: name, spec: spec, filters: filters, key: key)
        presets = TrackSortPresetStore.load(key: key)
    }

    mutating func updateName(id: UUID, to name: String) {
        if TrackSortPresetStore.updateName(id: id, to: name, key: key) {
            presets = TrackSortPresetStore.load(key: key)
        }
    }

    mutating func delete(id: UUID) {
        if TrackSortPresetStore.delete(id: id, key: key) {
            presets = TrackSortPresetStore.load(key: key)
        }
    }
}

// MARK: - 菜单条目

/// 排序菜单尾部：已存方案（一键应用）+ 保存当前 + 管理。
/// 宿主自己决定插在菜单的哪个位置。
struct TrackSortPresetMenuContent: View {
    let presets: [TrackSortPreset]
    let onApply: (TrackSortPreset) -> Void
    let onSaveCurrent: () -> Void
    let onManage: () -> Void

    var body: some View {
        if !presets.isEmpty {
            Divider()
            Menu {
                ForEach(presets) { preset in
                    Button {
                        onApply(preset)
                    } label: {
                        Text(preset.name)
                    }
                    .help(preset.displayDetail)
                    .accessibilityLabel(Text("\(preset.name)，\(preset.displayDetail)"))
                }
            } label: {
                Label("sort_presets".localized, systemImage: "bookmark")
            }
        }
        Button {
            onSaveCurrent()
        } label: {
            Label("sort_preset_save_current".localized, systemImage: "plus")
        }
        if !presets.isEmpty {
            Button {
                onManage()
            } label: {
                Label("sort_preset_manage".localized, systemImage: "slider.horizontal.3")
            }
        }
    }
}

// MARK: - 弹层

/// 保存当前排序（命名）/ 管理已存方案（改名、删除）。
struct TrackSortPresetSheet: View {
    let mode: TrackSortPresetSheetMode
    let presets: [TrackSortPreset]
    let onSave: (String) -> Void
    let onRename: (UUID, String) -> Void
    let onDelete: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var items: [TrackSortPreset] = []
    @State private var drafts: [UUID: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text(mode == .save ? "sort_preset_save_current".localized : "sort_preset_manage".localized)
                .font(.headline)
            if mode == .save {
                saveForm
            } else {
                manageList
            }
            HStack {
                Spacer()
                Button("cancel".localized) { dismiss() }
                if mode == .save {
                    Button("save".localized) { commitSave() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(trimmedNewName.isEmpty)
                } else {
                    Button("done".localized) { commitRenames() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(DesignTokens.space16)
        .frame(minWidth: 340, idealWidth: 380, minHeight: 240)
        #if os(iOS)
            // 封面毛玻璃底（统一入口；与库页面同源，玻璃未生效回落装饰底）
            .artworkGlassScreen {
                ScreenSpecificBackgroundView(screen: .library)
            }
        #endif
            .onAppear {
                items = presets
                drafts = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, $0.name) })
            }
    }

    // MARK: 保存

    private var saveForm: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            #if os(macOS)
                MacFormRow("sort_preset_name".localized) {
                    TextField("", text: $newName)
                        .macSettingsGlassField()
                        .onSubmit { commitSave() }
                }
            #else
                TextField("sort_preset_name".localized, text: $newName)
                    .macSettingsGlassField()
                    .onSubmit { commitSave() }
            #endif
            Text("sort_preset_saved".localized)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var trimmedNewName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commitSave() {
        guard !trimmedNewName.isEmpty else { return }
        onSave(trimmedNewName)
        dismiss()
    }

    // MARK: 管理

    private var manageList: some View {
        Group {
            if items.isEmpty {
                Text("sort_preset_empty".localized)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                List {
                    ForEach(items) { preset in
                        HStack(spacing: DesignTokens.space8) {
                            #if os(macOS)
                                TextField(
                                    "",
                                    text: Binding(
                                        get: { drafts[preset.id] ?? preset.name },
                                        set: { drafts[preset.id] = $0 }
                                    ),
                                    prompt: Text("sort_preset_name".localized)
                                )
                                .macSettingsGlassField()
                                .accessibilityLabel("sort_preset_name".localized)
                            #else
                                TextField(
                                    "sort_preset_name".localized,
                                    text: Binding(
                                        get: { drafts[preset.id] ?? preset.name },
                                        set: { drafts[preset.id] = $0 }
                                    )
                                )
                                .macSettingsGlassField()
                            #endif
                            Text(preset.displayDetail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Button {
                                onDelete(preset.id)
                                items.removeAll { $0.id == preset.id }
                                drafts[preset.id] = nil
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("sort_preset_delete".localized)
                            .accessibilityLabel(Text("sort_preset_delete".localized))
                        }
                        #if os(iOS)
                        .glassClearRowBackground()
                        #endif
                    }
                }
                .macSheetGlassListBackground()
                #if os(iOS)
                    // iOS：列表内容底让路给封面玻璃；玻璃未生效回落系统列表底
                    .artworkGlassGroupedList {
                        Color.clear
                    }
                #endif
                    .frame(minHeight: 120)
            }
        }
    }

    private func commitRenames() {
        for item in items {
            guard let draft = drafts[item.id], draft != item.name else { continue }
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != item.name else { continue }
            onRename(item.id, trimmed)
        }
        dismiss()
    }
}

// MARK: - 宿主接入

private struct TrackSortPresetSupportModifier: ViewModifier {
    @Binding var host: TrackSortPresetHostState
    let key: String
    let spec: TrackSortSpec
    let filters: TrackFilterSet?
    let onApply: (TrackSortPreset) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                if host.key != key {
                    host.reload(key: key)
                }
            }
            .macGlassSheet(item: Binding(
                get: { host.sheet },
                set: { host.sheet = $0 }
            )) { mode in
                TrackSortPresetSheet(
                    mode: mode,
                    presets: host.presets,
                    onSave: { name in
                        host.saveCurrent(name: name, spec: spec, filters: filters)
                    },
                    onRename: { id, name in
                        host.updateName(id: id, to: name)
                    },
                    onDelete: { id in
                        host.delete(id: id)
                    }
                )
            }
    }
}

extension View {
    /// 宿主接入排序方案：加载指定 key 的方案 + 保存/管理弹层。
    func trackSortPresetSupport(
        host: Binding<TrackSortPresetHostState>,
        key: String,
        spec: TrackSortSpec,
        filters: TrackFilterSet?,
        onApply: @escaping (TrackSortPreset) -> Void
    ) -> some View {
        modifier(TrackSortPresetSupportModifier(
            host: host,
            key: key,
            spec: spec,
            filters: filters,
            onApply: onApply
        ))
    }
}
