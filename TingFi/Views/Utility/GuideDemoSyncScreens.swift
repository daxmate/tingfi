//
//  GuideDemoSyncScreens.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「同步」演示页；Mac 设置页不含帮助目录）
//
//  用户 2026-12-10 拍板换方案：演示不再手绘复刻 App 界面，而是**复用真实组件**。
//  本文件按 393×852 真机 pt 排版（DemoPhoneCanvas 整体缩放），页面内容全部来自真机：
//    · 接收同步 / 同步数据 / 本机 / 已配对主机 / 添加主机  ← SyncSettingsSections.swift
//    · 扫码提示行                                   ← SyncScanHintSection（真机同一份）
//    · 确认卡 / 结果页 / 等待批准                     ← SyncPairConfirmCardView / SyncPairOutcomeView
//                                                    / SyncConnectProgressView
//  演示只提供 demo 数据（纯模型构造，不注入 IOSPassiveSyncCenter / AppServices）。
//  相机画面无法复用：黑色取景框 + 真机提示行（用户 2026-12-10 拍板接受）。
//  点按仍由外壳 DragGesture → GuideDemoFlow 按坐标判定（画布整体 allowsHitTesting(false)），
//  几何一律真机 pt，唯一来源 = GuideDemoSyncMetrics.swift。
//

import SwiftUI

// MARK: - 演示数据（纯模型；不碰任何单例 / 数据库 / 网络）

/// 演示用的同步账目与候选（与真机同类型，直接纯构造）。
enum DemoSyncFixture {
    /// 已应用 12 / 挂起 3 / 发送 8 / 忽略删除 0；缺口：未定位 2、缺父行 1。
    static var summary: IOSPassiveDataSyncSummary {
        var summary = IOSPassiveDataSyncSummary()
        summary.tally.accumulate(.applied, count: 12)
        summary.tally.accumulate(.suspended, count: 3)
        summary.tally.accumulate(.outbound, count: 8)
        summary.tally.accumulate(.unresolved, entity: .favorite, count: 2)
        summary.tally.accumulate(.skippedMissingParent, entity: .playlistItem, count: 1)
        summary.hasSessionData = true
        return summary
    }

    /// 已连接（Mac 推送中）：与 IOSPassiveSyncPresenter 同形，只是不走中心。
    static var presentation: IOSPassiveSyncPresentation {
        IOSPassiveSyncPresentation(
            symbol: "checkmark.circle.fill",
            titleKey: "sync_passive_state_connected",
            titleArg: guideDemoPeerName,
            detailKey: nil,
            detailArg: nil,
            receivedFiles: 0,
            lastBatchEntries: 0,
            failures: [],
            canReconnect: false
        )
    }

    /// 扫到的 Mac（确认卡）。
    static var peerCandidate: PeerCandidate {
        PeerCandidate(
            deviceID: guideDemoDeviceID,
            displayName: guideDemoPeerName,
            publicKeyRaw: nil,
            sessionNonce: nil,
            source: .qr,
            receivedAt: 0,
            isReplacement: false
        )
    }
}

// MARK: - 页面外壳（真机系统导航栏）

/// 演示页外壳：系统 inline 导航栏（标题 + 返回箭头），内容按真机 pt 自己排版。
/// 不用手绘导航条：导航栏就是系统的，返回箭头只为「看起来是被推入的页」。
private struct DemoSyncPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                    }
                }
        }
        .frame(width: DemoSyncMetrics.screenWidth, height: DemoPhoneMetrics.canvasHeight)
    }
}

// MARK: - 同步设置页（结果页 / 配对页共用）

/// 同步设置页的分段内容：真机组件按 DemoSyncMetrics 的 rect 摆放。
private struct DemoSyncSettingsPageBody: View {
    let layout: DemoSyncSettingsPageLayout
    let countRows: [SyncSummaryRowModel]
    let gapRows: [SyncSummaryRowModel]
    let entityRows: [SyncSummaryRowModel]
    let gapOpacity: Double
    let scroll: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(.systemGroupedBackground)

            ZStack(alignment: .topLeading) {
                sectionChrome(passive, headerKey: "sync_passive_section", footerKey: "sync_passive_footer")
                rowStack(layout.passive) {
                    SyncPassiveSectionContent(
                        presentation: DemoSyncFixture.presentation,
                        isConnected: true,
                        lyricsRows: [],
                        coverRows: []
                    )
                }

                sectionChrome(data, headerKey: "sync_run_data_section", footerKey: "sync_run_data_description")
                rowStack(layout.data) {
                    SyncDataSummaryRows(rows: countRows)
                    SyncDataSummaryRows(rows: gapRows)
                        .opacity(gapOpacity)
                    SyncEntityBreakdownRows(rows: entityRows)
                }

                sectionChrome(local, headerKey: "sync_this_device_section", footerKey: "sync_client_identity_footer")
                rowStack(layout.local) {
                    SyncLocalDeviceSectionContent(
                        deviceName: guideDemoLocalName,
                        deviceShortID: guideDemoShortID,
                        identityError: nil
                    )
                }

                sectionChrome(hosts, headerKey: "sync_paired_hosts", footerKey: nil)
                rowStack(layout.hosts) {
                    SyncHostsSection(hosts: [])
                }

                sectionChrome(addHost, headerKey: "sync_add_host", footerKey: "sync_add_host_footer")
                rowStack(layout.addHost) {
                    SyncAddHostSection()
                }
            }
            .frame(width: DemoSyncMetrics.screenWidth, height: layout.contentHeight, alignment: .topLeading)
            .offset(y: -scroll)
        }
        .clipped()
    }

    private var passive: DemoSyncSectionLayout { layout.passive }
    private var data: DemoSyncSectionLayout { layout.data }
    private var local: DemoSyncSectionLayout { layout.local }
    private var hosts: DemoSyncSectionLayout { layout.hosts }
    private var addHost: DemoSyncSectionLayout { layout.addHost }

    /// 卡片底 + 区标题 + 区尾说明（List insetGrouped 的分组外观）。
    private func sectionChrome(
        _ section: DemoSyncSectionLayout,
        headerKey: String,
        footerKey: String?
    ) -> some View {
        ZStack(alignment: .topLeading) {
            if let footer = section.footer, let footerKey {
                Text(footerKey.localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: DemoSyncMetrics.rowContentWidth, alignment: .leading)
                    .offset(x: footer.minX + DemoSyncMetrics.rowInset, y: footer.minY)
            }

            RoundedRectangle(cornerRadius: DemoSyncMetrics.cardRadius, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .frame(width: section.card.width, height: section.card.height)
                .offset(x: section.card.minX, y: section.card.minY)

            Text(headerKey.localized)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .offset(x: section.header.minX + DemoSyncMetrics.rowInset, y: section.header.minY)
        }
    }

    /// 卡内行们：VStack 自上而下排（行高由组件自己的 minHeight 决定，与布局常量同源）。
    private func rowStack(
        _ section: DemoSyncSectionLayout,
        @ViewBuilder rows: () -> some View
    ) -> some View {
        VStack(spacing: DesignTokens.space0) {
            rows()
        }
        .frame(width: DemoSyncMetrics.rowContentWidth, alignment: .leading)
        .offset(x: section.card.minX + DemoSyncMetrics.rowInset, y: section.card.minY)
    }
}

// MARK: - 配对

struct GuideDemoSyncPairingPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    var body: some View {
        DemoPhoneCanvas {
            page
        }
        .allowsHitTesting(false)
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    @ViewBuilder
    private var page: some View {
        switch step {
        case 0:
            settingsRoot
        case 1:
            syncPage(scroll: 0)
        case 2:
            syncPage(scroll: DemoSyncMetrics.settingsPage().maxScroll)
        case 3:
            scannerPage(overlay: .none)
        case 4:
            scannerPage(overlay: .confirm)
        case 5:
            waitingPage
        default:
            pairedPage
        }
    }

    // MARK: 设置根（第 0 步）

    private var settingsRoot: some View {
        DemoSyncPage(title: Localized.settings) {
            ZStack(alignment: .topLeading) {
                Color(.systemGroupedBackground)

                settingsCard(
                    DemoSyncMetrics.settingsRootFirstCard,
                    rows: [
                        ("appearance", "paintbrush.fill", Color.blue),
                        ("audio_settings", "waveform", Color.purple),
                    ]
                )
                settingsCard(
                    DemoSyncMetrics.settingsRootSyncCard,
                    rows: [("sync_settings", "arrow.triangle.2.circlepath", Color.green)]
                )
            }
        }
    }

    private func settingsCard(
        _ section: DemoSyncSectionLayout,
        rows: [(titleKey: String, systemImage: String, tint: Color)]
    ) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: DemoSyncMetrics.cardRadius, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .frame(width: section.card.width, height: section.card.height)
                .offset(x: section.card.minX, y: section.card.minY)

            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let rect = section.rows[index]
                DemoSettingsCategoryRow(
                    title: row.titleKey.localized,
                    systemImage: row.systemImage,
                    tint: row.tint
                )
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
            }
        }
    }

    // MARK: 同步页（第 1/2 步）

    private func syncPage(scroll: CGFloat) -> some View {
        let layout = DemoSyncMetrics.settingsPage()
        let summary = DemoSyncFixture.summary
        return DemoSyncPage(title: "sync_settings".localized) {
            DemoSyncSettingsPageBody(
                layout: layout,
                countRows: SyncSummaryRowModels.dataRows(summary).filter { !$0.isGap },
                gapRows: SyncSummaryRowModels.dataRows(summary).filter(\.isGap),
                entityRows: SyncSummaryRowModels.entityRows(summary),
                gapOpacity: 1,
                scroll: scroll
            )
        }
    }

    // MARK: 扫码（第 3/4 步）

    private enum ScannerOverlay {
        case none
        case confirm
    }

    /// 取景框 + 真机提示行（相机画面无法复用：黑色取景框是既定默认）。
    private var scannerContent: some View {
        VStack(spacing: DesignTokens.space0) {
            ZStack {
                Color.black
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: DesignTokens.font52, weight: .thin))
                    .foregroundStyle(.white.opacity(0.18))
            }
            .frame(maxWidth: .infinity)
            .frame(height: DemoSyncMetrics.viewfinderHeight)

            SyncScanHintSection()

            Spacer(minLength: DesignTokens.space0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemBackground))
    }

    private func scannerPage(overlay: ScannerOverlay) -> some View {
        DemoSyncPage(title: "sync_scan_qr".localized) {
            ZStack(alignment: .topLeading) {
                scannerContent
                switch overlay {
                case .none:
                    EmptyView()
                case .confirm:
                    Color.black.opacity(0.32)
                    confirmCard
                }
            }
        }
    }

    /// 确认卡（真机 SyncPairConfirmCardView；标题行与真机确认页一致）。
    private var confirmCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space16) {
            Text("sync_confirm_pair_title".localized)
                .font(.headline)
            SyncPairConfirmCardView(
                candidate: DemoSyncFixture.peerCandidate,
                awaitingPublicKey: false,
                onConfirm: {},
                onCancel: {}
            )
        }
        .padding(DemoSyncMetrics.confirmPadding)
    }

    // MARK: 等待批准 / 完成（第 5/6 步）

    private var waitingPage: some View {
        DemoSyncPage(title: "sync_scan_qr".localized) {
            VStack(spacing: DesignTokens.space0) {
                Spacer()
                SyncConnectProgressView(
                    symbol: "iphone.and.arrow.forward",
                    text: "sync_connect_waiting_approval".localized
                )
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        }
    }

    private var pairedPage: some View {
        DemoSyncPage(title: "sync_scan_qr".localized) {
            VStack(spacing: DesignTokens.space0) {
                Spacer()
                SyncPairOutcomeView(
                    symbol: "checkmark.circle.fill",
                    title: "sync_connect_paired_title".localized,
                    message: "sync_connect_paired_message".localized(with: guideDemoPeerName),
                    actionTitle: Localized.done,
                    onAction: {},
                    symbolColor: .green
                )
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        }
    }
}

// MARK: - 设置分类行（临时占位）

/// 设置分类入口行：与真机 SettingsView 的 SettingsCategoryRow 同款（圆角方形图标底 + 标题）。
///
/// 真机那一份目前是 private（SettingsView.swift），本批不能改设置相关真机文件；
/// 批 C 把行组件公开后这里换成真机组件（批 E 集成时处理）。
private struct DemoSettingsCategoryRow: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: DesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.system(size: DesignTokens.font15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.radius6, style: .continuous)
                        .fill(tint.opacity(0.16))
                )

            Text(title)

            Spacer(minLength: DesignTokens.space0)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, DemoSyncMetrics.rowInset)
    }
}

// MARK: - 同步结果

struct GuideDemoSyncResultPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    private var layout: DemoSyncSettingsPageLayout { DemoSyncMetrics.settingsPage() }
    private var scroll: CGFloat { DemoSyncMetrics.scrollOffset(flow.syncScroll) }

    var body: some View {
        DemoPhoneCanvas {
            DemoSyncPage(title: "sync_settings".localized) {
                DemoSyncSettingsPageBody(
                    layout: layout,
                    countRows: rows.filter { !$0.isGap },
                    gapRows: rows.filter(\.isGap),
                    entityRows: SyncSummaryRowModels.entityRows(DemoSyncFixture.summary),
                    gapOpacity: step >= 2 ? 1 : 0,
                    scroll: scroll
                )
            }
        }
        .allowsHitTesting(false)
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    /// 计数行用外壳的递增数字（0→N 的观感）；点开的行显示解释（既有 key，不新增文案）。
    private var rows: [SyncSummaryRowModel] {
        SyncSummaryRowModels.dataRows(DemoSyncFixture.summary).enumerated().map { index, row in
            let count = index < flow.counts.count ? flow.counts[index] : row.count
            let hint = flow.expandedGap == index ? explanation(for: index) : row.hint
            return SyncSummaryRowModel(
                id: row.id,
                label: row.label,
                count: count,
                isGap: row.isGap,
                hint: hint
            )
        }
    }

    /// 每个计数行 / 缺口行对应的说明（不造新 key：无专属 hint 的行用同区说明与 footer）。
    private func explanation(for index: Int) -> String {
        switch index {
        case 0:
            return "sync_run_data_description".localized
        case 1:
            return "sync_run_data_pending_hint".localized(with: flow.counts[1])
        case 2:
            return "sync_run_data_description".localized
        case 3:
            return "sync_run_data_footer".localized
        case 4:
            return "sync_run_data_unresolved_hint".localized(with: 2)
        default:
            return "sync_run_data_skipped_parent_hint".localized(with: 1)
        }
    }
}
