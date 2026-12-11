//
//  SyncSettingsView.swift
//  TingFi
//
//  局域网同步（S2, M1-UI）iOS 同步设置页（docs §10 Client 侧）：
//  1. 本机 Device ID（短格式；本端是移动端身份，展示便于主机核对/手输反向配对）
//  2. 已配对主机列表（role == .host 的记录，可删除 = 撤销配对）
//  3. 添加入口：扫码（AVCaptureSession → receivedQR 流程）/ 手输 ID
//
//  数据源纯函数统一走 SyncDeviceList（行为单一事实源）：hosts 过滤 /
//  短 ID 展示；本页只做呈现与删除动作。
//

import SwiftUI

/// iOS 同步设置页。
struct SyncSettingsView: View {
    @State private var identity: SyncIdentity?
    @State private var identityError: String?
    /// 本机展示名（进入页面/保存后从 `LocalDeviceNameStore` 刷新；用户可改）
    @State private var deviceName = ""
    @State private var hosts: [PeerDevice] = []
    @State private var loadError: String?
    @State private var pendingUnpair: PeerDevice?
    /// App 级被动同步中心（Mac 推送接收状态；T4/T5）
    /// 2026-09-19 批 2：由组合根（`TingFiApp`）环境注入，不再直连 `.shared`。
    @Environment(IOSPassiveSyncCenter.self) private var passiveSync
    /// 运行时装配自检事实（L5：本端声明的能力真的装配上了吗；缺口 = 0 时面板空态）
    /// 2026-09-20 批 6-8：迁 `@Observable` ⇒ 改环境注入（组合根 `TingFiApp` 装配，与 passiveSync 同款）。
    @Environment(SyncWiringFactsStore.self) private var wiringFacts
    /// 歌单自定义封面读取失败的登记（INV-22 另一半：读不到必须计数并上屏）。
    @Environment(PlaylistCoverLoadFailuresStore.self) private var coverFailures
    /// 2026-09-19 批 4：无状态服务入口（组合根 `AppServices` 注入）
    @Environment(AppServices.self) private var services

    private let deviceStore = DeviceStore()

    var body: some View {
        settingsList
            .alert(
                "sync_load_failed_title".localized,
                isPresented: Binding(
                    get: { loadError != nil },
                    set: { if !$0 { loadError = nil } }
                )
            ) {
                Button(Localized.ok) {}
            } message: {
                Text(loadError ?? "")
            }
            .confirmationDialog(
                "sync_unpair_confirm_title".localized,
                isPresented: Binding(
                    get: { pendingUnpair != nil },
                    set: { if !$0 { pendingUnpair = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingUnpair
            ) { device in
                Button("sync_unpair".localized, role: .destructive) {
                    unpair(device)
                }
                Button(Localized.cancel, role: .cancel) {}
            } message: { device in
                Text("sync_unpair_confirm_message".localized(with: SyncDeviceList.displayName(device)))
            }
    }

    private var settingsList: some View {
        List {
            // MARK: 接收同步（Mac → 本机推送的落地状态）
            Section {
                passiveSyncRow
            } header: {
                Text("sync_passive_section".localized)
            } footer: {
                Text("sync_passive_footer".localized)
            }
            .glassClearRowBackground()

            // MARK: 同步数据（帧 8/9）账目 —— 手机侧也能看见「同步了什么 / 丢了多少」（2026-09-15）
            Section {
                // 装配自检（L5）：缺口 > 0 才显示一行；缺口 = 0 = 空态（判定全在纯逻辑里）。
                if let wiringRow = SyncWiringSelfCheckPresenter.gapRow(wiringFacts.gaps) {
                    wiringSelfCheckRow(wiringRow)
                }
                if passiveSync.dataSummary.hasSessionData {
                    dataSyncSummaryRows
                } else {
                    Text("sync_run_data_result_none".localized)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("sync_run_data_section".localized)
            } footer: {
                Text("sync_run_data_description".localized)
            }
            .glassClearRowBackground()

            // MARK: 本机
            Section {
                // 版式在 SyncSettingsSections.swift（演示共用）；本页只取数。
                SyncLocalDeviceSectionContent(
                    deviceName: deviceName,
                    deviceShortID: identity.map { shortID($0.deviceID) },
                    identityError: identityError,
                    nameEditorDestination: AnyView(
                        SyncDeviceNameEditorView(initialName: deviceName, store: services.localDeviceName) {
                            deviceName = services.localDeviceName.name
                        }
                    )
                )
            } header: {
                Text("sync_this_device_section".localized)
            } footer: {
                Text("sync_client_identity_footer".localized)
            }
            .glassClearRowBackground()

            // MARK: 跨端续播（播放位置）——与 Mac 同步面板**同一个设置项**（2026-11-25 起默认开）
            //
            // 2026-09-15：开关只有面板入口时，手机端读到的永远是旧默认值（当时默认关）——
            // 于是「开一台 = 单向」成为默认事实。这里补上 iOS 入口，两端都开才真正双向。
            // 绑定直接读写 `DeleteSettings`（无本地 @State），避免双源不同步。
            Section {
                Toggle(
                    "sync_run_playback_position_toggle".localized,
                    isOn: Binding(
                        get: { DeleteSettings.load().syncPlaybackPositionEnabled },
                        set: { newValue in
                            var settings = DeleteSettings.load()
                            settings.syncPlaybackPositionEnabled = newValue
                            settings.save()
                        }
                    )
                )
            } footer: {
                Text("sync_run_playback_position_help".localized)
            }
            .glassClearRowBackground()

            // MARK: 已配对主机
            Section {
                SyncHostsSection(
                    hosts: hosts,
                    onUnpair: { pendingUnpair = $0 },
                    onDelete: { unpairHosts(at: $0) }
                )
            } header: {
                Text("sync_paired_hosts".localized)
            }
            .glassClearRowBackground()

            // MARK: 添加主机
            Section {
                SyncAddHostSection(
                    scanDestination: AnyView(SyncQRScannerView()),
                    manualDestination: AnyView(SyncManualEntryView())
                )
            } header: {
                Text("sync_add_host".localized)
            } footer: {
                Text("sync_add_host_footer".localized)
            }
            .glassClearRowBackground()
        }
        // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        .navigationTitle("sync_settings".localized)
        .navigationBarTitleDisplayMode(.inline)
        // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
        .toolbarBackground(.clear, for: .navigationBar)
        .toolbarBackground(.clear, for: .automatic)
        .onAppear {
            loadIdentityIfNeeded()
            reloadHosts()
            // 本机名称：每次进页都从 store 取值（编辑页返回也走这里刷新）
            deviceName = services.localDeviceName.name
            // 幂等：进页时确保被动端在跑（配对完成后也由此重新检查主机）
            passiveSync.start()
        }
    }

    // MARK: - 装配自检（L5）

    /// 装配自检行：一行说明「缺了什么 / 影响什么」（缺失能力名列表来自探针本地化文案）。
    /// View 不做任何判断——行要不要出现、缺几项，全部来自 `SyncWiringSelfCheckPresenter`。
    private func wiringSelfCheckRow(_ row: SyncWiringSelfCheckPresenter.GapRow) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            Text(row.labelKey.localized(with: row.count))
                .font(.callout)
                .foregroundStyle(.orange)
            Text(row.hintKey.localized(with: row.probeLabelKeys.map { $0.localized }.joined(separator: ", ")))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 数据同步账目（帧 8/9）

    /// 手机侧的同步数据账目：正常计数行 + 缺口行 + 按实体披露。
    /// 行模型由 Presenter 投影生成（纯逻辑可单测），版式在 SyncSettingsSections.swift（演示共用）。
    @ViewBuilder
    private var dataSyncSummaryRows: some View {
        let summary = passiveSync.dataSummary
        SyncDataSummaryRows(rows: SyncSummaryRowModels.dataRows(summary))
        SyncEntityBreakdownRows(rows: SyncSummaryRowModels.entityRows(summary))
    }

    // MARK: - 接收同步状态

    private var passiveSyncRow: some View {
        SyncPassiveSectionContent(
            presentation: IOSPassiveSyncPresenter.presentation(
                state: passiveSync.state,
                summary: passiveSync.summary,
                hasPairedHost: passiveSync.pairedHostCount > 0
            ),
            isConnected: passiveSync.state.isConnected,
            lyricsRows: SyncEntityOutcomeDisclosure.lyricsRows(
                discarded: passiveSync.summary.discardedLyrics.count,
                pendingResend: 0,
                keptLocal: passiveSync.summary.keptLocalLyrics.count,
                manual: SyncManualLyricsTally(
                    installed: passiveSync.summary.manualLyricsInstalled.count,
                    discarded: passiveSync.summary.manualLyricsDiscarded.count,
                    keptLocal: passiveSync.summary.manualLyricsKeptLocal.count
                )
            ),
            coverRows: SyncEntityOutcomeDisclosure.coverRows(unavailable: coverFailures.count),
            onReconnect: { passiveSync.reconnectNow() }
        )
    }

    // MARK: - 数据

    private func loadIdentityIfNeeded() {
        guard identity == nil else { return }
        do {
            identity = try SyncIdentityStore().loadOrCreateIdentity()
        } catch {
            identityError = error.localizedDescription
        }
    }

    private func reloadHosts() {
        do {
            hosts = SyncDeviceList.hosts(in: try deviceStore.all())
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func unpairHosts(at offsets: IndexSet) {
        for index in offsets where hosts.indices.contains(index) {
            unpair(hosts[index])
        }
    }

    private func unpair(_ device: PeerDevice) {
        do {
            try deviceStore.remove(peerID: device.peerID)
            reloadHosts()
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func shortID(_ fullID: String) -> String {
        guard let parts = DeviceID.shortComparisonParts(fullID) else { return fullID }
        return "\(parts.first)…\(parts.last)"
    }
}

#Preview {
    NavigationView {
        SyncSettingsView()
    }
    // Preview 是组合根之外的第二个合法装配点（App 根注入不覆盖画布）→ 显式装配。
    // 代价：这两行占棘轮预算（预算账本见 TingFiTests/Fixtures/shared-singleton-budget-plan.md）。
    .environment(IOSPassiveSyncCenter.shared)
    .environment(PlaylistCoverLoadFailuresStore.shared)
    // 批 6-8：装配自检事实 store 迁 `@Observable` ⇒ 本页改环境注入，预览需显式装配。
    .environment(SyncWiringFactsStore.shared)
}
