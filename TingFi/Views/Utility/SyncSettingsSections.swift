//
//  SyncSettingsSections.swift
//  TingFi
//
// target: ios-only（iOS 同步设置页的分段展示层：真机 SyncSettingsView 与帮助页演示共用）
//
//  2026-12-11 从 SyncSettingsView.swift 拆出（视觉逐行照搬，取值换参数 → 真机行为零变化）。
//  分工：SyncSettingsView 只负责取数（身份 / 主机 / 被动同步中心 / 装配自检）与删除副作用；
//  本文件只负责「长什么样」。帮助页演示复用同一份版式，只喂 demo 数据 ——
//  真机改版式，演示自动跟随，不再手绘第二份同步页。
//
//  为什么不能整屏复用 SyncSettingsView：它的 .onAppear（:205）会创建 Keychain 身份
//  （loadOrCreateIdentity）并启动被动同步监听（passiveSync.start()），演示绝不能触发。
//
//  行模型（SyncSummaryRowModel）是「账目 → 行」的唯一形状：真机由 IOSPassiveDataSyncPresenter /
//  SyncEntityOutcomeDisclosure 生成；演示直接构造同一形状（数字可喂「显示用计数」，
//  用于保留 0→N 的递增观感），版式仍然只有这一份。
//

import SwiftUI

/// 同步设置页各分段的公共尺寸（真机 pt；真机 List 与演示画布都读这里）。
enum SyncSectionLayout {
    /// List 行最小高度（系统 insetGrouped 的 44pt）
    static let rowMinHeight: CGFloat = 44
}

// MARK: - 行模型（纯数据，零 IO）

/// 一行「同步数据」账目（计数行 / 缺口行 / 按实体披露行）。
struct SyncSummaryRowModel: Identifiable, Equatable {
    let id: Int
    /// 已本地化的行文案（真机与演示取同一 key）
    let label: String
    /// 显示用计数（真机来自账目；演示可喂递增中的值，数据源仍是同一份 Presenter）
    let count: Int
    /// 缺口行：计数橙色 + 下方说明
    let isGap: Bool
    /// 缺口行的说明文案（已本地化；nil = 不显示）
    let hint: String?
}

/// 行模型的唯一构造（真机与演示共用同一套 Presenter）。
enum SyncSummaryRowModels {
    /// 正常计数行（4 行，恒出现）+ 缺口行（计数 > 0 才出现）。
    static func dataRows(_ summary: IOSPassiveDataSyncSummary) -> [SyncSummaryRowModel] {
        var rows: [SyncSummaryRowModel] = []
        for (index, row) in IOSPassiveDataSyncPresenter.countRows(summary).enumerated() {
            rows.append(
                SyncSummaryRowModel(
                    id: index,
                    label: row.labelKey.localized,
                    count: row.count,
                    isGap: false,
                    hint: nil
                )
            )
        }
        for (index, row) in IOSPassiveDataSyncPresenter.gapRows(summary).enumerated() {
            rows.append(
                SyncSummaryRowModel(
                    id: 100 + index,
                    label: row.labelKey.localized,
                    count: row.count,
                    isGap: true,
                    hint: row.hintKey.map { $0.localized(with: row.count) }
                )
            )
        }
        return rows
    }

    /// 按实体披露（INV-18 后半句）：只出计数 > 0 的 (结果, 实体) 行。
    static func entityRows(_ summary: IOSPassiveDataSyncSummary) -> [SyncSummaryRowModel] {
        SyncEntityOutcomeDisclosure.rows(summary.tally).enumerated().map { index, row in
            SyncSummaryRowModel(
                id: 1000 + index,
                label: SyncEntityOutcomeDisclosure.rowLabel(row),
                count: row.count,
                isGap: true,
                hint: nil
            )
        }
    }
}

// MARK: - 同步数据区

/// 「同步数据」区：正常计数行 + 缺口行（缺口带一句说明）。
/// 数字与顺序全部来自调用方传进来的行模型 —— 本组件不自算任何计数（INV-19）。
struct SyncDataSummaryRows: View {
    let rows: [SyncSummaryRowModel]

    var body: some View {
        ForEach(rows) { row in
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                LabeledContent(row.label) {
                    Text("\(row.count)")
                        .foregroundStyle(row.isGap ? Color.orange : Color.secondary)
                }
                if let hint = row.hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: SyncSectionLayout.rowMinHeight, alignment: .leading)
        }
    }
}

/// 「按实体披露」块：区标题 + 明细行（计数一律橙色）。
/// 行要不要出现、出现几行，全由调用方传进来的行模型决定（UI 不枚举实体）。
struct SyncEntityBreakdownRows: View {
    let rows: [SyncSummaryRowModel]

    var body: some View {
        if !rows.isEmpty {
            Text(SyncEntityOutcomeDisclosure.breakdownTitleKey.localized)
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(rows) { row in
                LabeledContent(row.label) {
                    Text("\(row.count)")
                        .foregroundStyle(.orange)
                }
                .frame(minHeight: SyncSectionLayout.rowMinHeight)
            }
        }
    }
}

// MARK: - 接收同步区

/// 「接收同步」区：连接态一行（图标 + 状态 + 重连）+ 落位/批次/歌词/封面/失败清单。
/// 所有数字与文案 key 都由 presentation 与传入的披露行给，本组件不自算。
struct SyncPassiveSectionContent: View {
    let presentation: IOSPassiveSyncPresentation
    /// 是否已连接（图标着色：连接中/已连接 = 绿）
    let isConnected: Bool
    /// 对齐歌词披露行（SyncEntityOutcomeDisclosure.lyricsRows 的结果）
    let lyricsRows: [SyncEntityOutcomeDisclosure.FileRow]
    /// 歌单自定义封面披露行（SyncEntityOutcomeDisclosure.coverRows 的结果）
    let coverRows: [SyncEntityOutcomeDisclosure.FileRow]
    var onReconnect: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack(spacing: DesignTokens.space12) {
                Image(systemName: presentation.symbol)
                    .font(.system(size: DesignTokens.font20))
                    .foregroundStyle(isConnected ? Color.green : Color.secondary)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    Text(localizedTitle)
                        .fontWeight(.medium)
                    if let detail = localizedDetail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if presentation.canReconnect {
                    Button("sync_passive_reconnect".localized) {
                        onReconnect()
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                }
            }

            if presentation.receivedFiles > 0 {
                Text("sync_passive_progress_received".localized(with: presentation.receivedFiles))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if presentation.lastBatchEntries > 0 {
                Text("sync_passive_progress_batch".localized(with: presentation.lastBatchEntries))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // F2 对齐歌词：丢弃 / 保留本端 必须计数上屏（行与文案 key 来自唯一投影）。
            if !lyricsRows.isEmpty {
                Text(SyncEntityOutcomeDisclosure.lyricsSectionTitleKey.localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(lyricsRows.enumerated()), id: \.offset) { _, row in
                    fileRow(row)
                }
            }
            // 歌单自定义封面读不到（INV-22 另一半，2026-09-16）。
            if !coverRows.isEmpty {
                Text(SyncEntityOutcomeDisclosure.coverSectionTitleKey.localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(coverRows.enumerated()), id: \.offset) { _, row in
                    fileRow(row)
                }
            }
            if !presentation.failures.isEmpty {
                Text("sync_passive_progress_failures".localized(with: presentation.failures.count))
                    .font(.caption)
                    .foregroundStyle(.red)
                ForEach(Array(presentation.failures.prefix(3).enumerated()), id: \.offset) { _, failure in
                    Text(failureLine(failure))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.vertical, DesignTokens.space2)
    }

    private func fileRow(_ row: SyncEntityOutcomeDisclosure.FileRow) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            LabeledContent(row.labelKey.localized(with: row.count)) {
                Text("\(row.count)")
                    .foregroundStyle(row.isGap ? Color.orange : Color.secondary)
            }
            if let hintKey = row.hintKey {
                Text(hintKey.localized(with: row.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var localizedTitle: String {
        guard let arg = presentation.titleArg else { return presentation.titleKey.localized }
        return presentation.titleKey.localized(with: arg)
    }

    private var localizedDetail: String? {
        guard let key = presentation.detailKey else { return nil }
        guard let arg = presentation.detailArg else { return key.localized }
        return key.localized(with: arg)
    }

    private func failureLine(_ failure: SyncPushFailure) -> String {
        let path = failure.relativePath.isEmpty ? "—" : failure.relativePath
        return "\(path) · \(IOSPassiveSyncPresenter.reasonKey(failure.reason).localized)"
    }
}

// MARK: - 本机区

/// 「本机」区：设备名（真机是编辑页入口）+ 本机设备 ID（短样式）。
struct SyncLocalDeviceSectionContent: View {
    let deviceName: String
    /// 设备短 ID（nil = 身份还没读出来 → 进度圈 / 错误行）
    let deviceShortID: String?
    let identityError: String?
    /// 名称行的编辑页（真机传 SyncDeviceNameEditorView；演示不导航 → nil）
    var nameEditorDestination: AnyView?

    var body: some View {
        if let nameEditorDestination {
            NavigationLink {
                nameEditorDestination
            } label: {
                nameRow
            }
        } else {
            nameRow
        }

        if let deviceShortID {
            LabeledContent("sync_this_device".localized) {
                Text("sync_device_id_short".localized(with: deviceShortID))
                    .font(.system(.subheadline, design: .monospaced))
                    .textSelection(.enabled)
            }
        } else if let identityError {
            Text(identityError)
                .font(.callout)
                .foregroundStyle(.red)
        } else {
            ProgressView()
        }
    }

    private var nameRow: some View {
        LabeledContent("sync_device_name".localized) {
            Text(deviceName)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - 已配对主机区

/// 「已配对主机」区：空态一行 / 主机行（可撤销配对）。
struct SyncHostsSection: View {
    let hosts: [PeerDevice]
    /// 行内「−」按钮（真机 = 弹确认对话框；演示 nil = 不显示按钮）
    var onUnpair: ((PeerDevice) -> Void)?
    /// 左滑删除（真机 List 的 .onDelete；演示 nil = 无删除）
    var onDelete: ((IndexSet) -> Void)?

    var body: some View {
        if hosts.isEmpty {
            Text("sync_no_paired_hosts".localized)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(minHeight: SyncSectionLayout.rowMinHeight, alignment: .leading)
        } else if let onDelete {
            ForEach(hosts, id: \.peerID) { device in
                SyncPairedHostRow(device: device, onUnpair: onUnpair)
            }
            .onDelete(perform: onDelete)
        } else {
            ForEach(hosts, id: \.peerID) { device in
                SyncPairedHostRow(device: device, onUnpair: onUnpair)
            }
        }
    }
}

/// 一条主机行：主机图标 + 展示名 + 短 ID +「−」（撤销配对）。
struct SyncPairedHostRow: View {
    let device: PeerDevice
    var onUnpair: ((PeerDevice) -> Void)?

    var body: some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: "macpro.gen3")
                .font(.system(size: DesignTokens.font20))
                .foregroundStyle(.secondary)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(SyncDeviceList.displayName(device))
                    .fontWeight(.medium)
                Text(SyncDeviceList.shortIDText(device) ?? device.peerID)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let onUnpair {
                Button {
                    onUnpair(device)
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, DesignTokens.space2)
        .frame(minHeight: SyncSectionLayout.rowMinHeight)
    }
}

// MARK: - 添加主机区

/// 「添加主机」区：扫码 / 手输两个入口。
/// 真机传两个导航目标（NavigationLink）；演示不导航 → nil（只渲染同样的两行）。
struct SyncAddHostSection: View {
    var scanDestination: AnyView?
    var manualDestination: AnyView?

    var body: some View {
        addHostRow(
            titleKey: "sync_scan_qr",
            systemImage: "qrcode.viewfinder",
            destination: scanDestination
        )
        addHostRow(
            titleKey: "sync_manual_input",
            systemImage: "keyboard",
            destination: manualDestination
        )
    }

    @ViewBuilder
    private func addHostRow(titleKey: String, systemImage: String, destination: AnyView?) -> some View {
        if let destination {
            NavigationLink {
                destination
            } label: {
                Label(titleKey.localized, systemImage: systemImage)
            }
        } else {
            Label(titleKey.localized, systemImage: systemImage)
                .frame(minHeight: SyncSectionLayout.rowMinHeight, alignment: .leading)
        }
    }
}

// MARK: - 扫码页提示行

/// 扫码页的提示两行（真机 SyncQRScannerView 与演示共用；相机画面无法复用）。
struct SyncScanHintSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space10) {
            Label("sync_scan_hint".localized, systemImage: "qrcode.viewfinder")
                .font(.callout)
            Text("sync_scan_subhint".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(DesignTokens.space20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
