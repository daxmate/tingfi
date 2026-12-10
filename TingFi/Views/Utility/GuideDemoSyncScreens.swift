//
//  GuideDemoSyncScreens.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「同步」演示页；Mac 设置页不含帮助目录）
//
//  配对：设置 → 同步 → 添加主机 → 扫码 → 确认 → 等待批准 → 配对完成（recon §5）。
//  结果：设置 → 同步 →「数据」区四行计数 + 橙色缺口 + 点开解释（recon §6）。
//  不画数字配对码、不画 Mac 设置页；ID 用 52 字符样式（8 组 × 7 字符）。
//

import SwiftUI

// MARK: - 几何

enum GuideDemoSyncMetrics {
    // 同步页（配对）
    static let localHeaderY: CGFloat = 42
    static let localCardY: CGFloat = 54
    static let localCardHeight: CGFloat = 44
    static let pairedHeaderY: CGFloat = 106
    static let pairedCardY: CGFloat = 118
    static let pairedCardHeight: CGFloat = 26
    static let addHeaderY: CGFloat = 152
    static let addCardY: CGFloat = 164

    static var addHostRow: CGRect {
        CGRect(x: GuideDemoUI.pagePad, y: addCardY, width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)
    }

    // 添加主机
    static let optionTop: CGFloat = 42

    static func addHostOption(_ index: Int) -> CGRect {
        CGRect(
            x: GuideDemoUI.pagePad,
            y: optionTop + CGFloat(index) * GuideDemoUI.rowHeight,
            width: GuideDemoUI.contentWidth,
            height: GuideDemoUI.rowHeight
        )
    }

    // 扫码 / 确认
    static let scannerRect = CGRect(x: 8, y: 42, width: 184, height: 148)
    static let confirmCard = CGRect(x: 16, y: 104, width: 168, height: 194)
    static let confirmButton = CGRect(x: 32, y: 236, width: 136, height: 22)

    // 同步结果页（内容相对内容区顶部，页面绝对 y = 34 + contentY - scroll）
    static let scrolledOffset: CGFloat = 46
    static let dataHeaderY: CGFloat = 56
    static let dataCardY: CGFloat = 68
    static let dataRowHeight: CGFloat = 18
    static let gapRowHeight: CGFloat = 26
    static let gapTop: CGFloat = 142
    static let hintTop: CGFloat = 196

    static func dataRow(_ index: Int) -> CGRect {
        CGRect(x: 8, y: dataCardY + CGFloat(index) * dataRowHeight, width: 184, height: dataRowHeight)
    }

    static func gapRow(_ index: Int) -> CGRect {
        CGRect(x: 8, y: gapTop + CGFloat(index) * gapRowHeight, width: 184, height: gapRowHeight)
    }

    /// 命中 → 展开哪一条说明（0…3 计数行，4 未定位，5 缺依赖）
    static func dataRowIndex(at point: CGPoint, scroll: CGFloat) -> Int? {
        let local = CGPoint(x: point.x, y: point.y - GuideDemoUI.navHeight + scroll)
        for index in 0 ..< 4 where dataRow(index).contains(local) {
            return index
        }
        for index in 0 ..< 2 where gapRow(index).contains(local) {
            return 4 + index
        }
        return nil
    }
}

// MARK: - 配对

struct GuideDemoSyncPairingPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    private var palette: GuideDemoPalette { .light }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)
            switch step {
            case 0:
                GuideDemoSettingsRootPage(accentColor: accentColor)
            case 1:
                syncSettings
            case 2:
                addHost
            case 3, 4, 5:
                scanner(dimmed: step != 3, overlay: step)
            default:
                success
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    // MARK: 同步页

    private var syncSettings: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "sync_settings".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            GuideDemoSectionHeader(text: "sync_this_device_section".localized, palette: palette, y: GuideDemoSyncMetrics.localHeaderY)
            GuideDemoCardBackground(
                palette: palette,
                y: GuideDemoSyncMetrics.localCardY,
                height: GuideDemoSyncMetrics.localCardHeight
            )
            valueRow(
                label: "sync_device_name".localized,
                value: guideDemoLocalName,
                y: GuideDemoSyncMetrics.localCardY
            )
            valueRow(
                label: "sync_this_device".localized,
                value: "sync_device_id_short".localized(with: guideDemoShortID),
                y: GuideDemoSyncMetrics.localCardY + GuideDemoUI.rowHeight
            )

            GuideDemoSectionHeader(text: "sync_paired_hosts".localized, palette: palette, y: GuideDemoSyncMetrics.pairedHeaderY)
            GuideDemoCardBackground(
                palette: palette,
                y: GuideDemoSyncMetrics.pairedCardY,
                height: GuideDemoSyncMetrics.pairedCardHeight
            )
            Text("sync_no_paired_hosts".localized)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.secondary)
                .demoPlace(x: GuideDemoUI.pagePad + GuideDemoUI.cardPad, y: GuideDemoSyncMetrics.pairedCardY, width: GuideDemoUI.contentWidth - GuideDemoUI.cardPad * 2, height: GuideDemoSyncMetrics.pairedCardHeight)

            GuideDemoSectionHeader(text: "sync_add_host".localized, palette: palette, y: GuideDemoSyncMetrics.addHeaderY)
            GuideDemoCardBackground(palette: palette, y: GuideDemoSyncMetrics.addCardY, height: GuideDemoUI.rowHeight)
            GuideDemoCategoryRow(
                icon: "plus.circle",
                title: "sync_add_host".localized,
                tint: accentColor,
                palette: palette
            )
            .demoPlace(x: GuideDemoUI.pagePad, y: GuideDemoSyncMetrics.addCardY, width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)
        }
    }

    private func valueRow(label: String, value: String, y: CGFloat) -> some View {
        HStack(spacing: DesignTokens.space6) {
            Text(label)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.primary)
            Spacer(minLength: DesignTokens.space0)
            Text(value)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(height: GuideDemoUI.rowHeight)
        .demoPlace(x: GuideDemoUI.pagePad, y: y, width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)
    }

    // MARK: 添加主机

    private var addHost: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "sync_add_host".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            GuideDemoCardBackground(
                palette: palette,
                y: GuideDemoSyncMetrics.optionTop,
                height: GuideDemoUI.rowHeight * 2
            )
            GuideDemoCategoryRow(
                icon: "qrcode.viewfinder",
                title: "sync_scan_qr".localized,
                tint: palette.primary,
                palette: palette,
                showsChevron: false
            )
            .demoPlace(x: GuideDemoUI.pagePad, y: GuideDemoSyncMetrics.optionTop, width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)

            GuideDemoCategoryRow(
                icon: "keyboard",
                title: "sync_manual_input".localized,
                tint: palette.primary,
                palette: palette,
                showsChevron: false
            )
            .demoPlace(
                x: GuideDemoUI.pagePad,
                y: GuideDemoSyncMetrics.optionTop + GuideDemoUI.rowHeight,
                width: GuideDemoUI.contentWidth,
                height: GuideDemoUI.rowHeight
            )
        }
    }

    // MARK: 扫码 / 确认 / 等待

    @ViewBuilder
    private func scanner(dimmed: Bool, overlay: Int) -> some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "sync_scan_qr".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(.black)
                .overlay {
                    RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: GuideDemoUI.successIcon, weight: .thin))
                        .foregroundStyle(.white.opacity(0.18))
                }
                .demoPlace(
                    x: GuideDemoSyncMetrics.scannerRect.minX,
                    y: GuideDemoSyncMetrics.scannerRect.minY,
                    width: GuideDemoSyncMetrics.scannerRect.width,
                    height: GuideDemoSyncMetrics.scannerRect.height
                )

            Text("sync_scan_hint".localized)
                .font(.system(size: GuideDemoUI.hint))
                .foregroundStyle(palette.primary)
                .lineLimit(2)
                .demoPlace(x: GuideDemoUI.pagePad, y: 198, width: GuideDemoUI.contentWidth, height: 20)

            Text("sync_scan_subhint".localized)
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .lineLimit(2)
                .demoPlace(x: GuideDemoUI.pagePad, y: 222, width: GuideDemoUI.contentWidth, height: 18)

            if dimmed {
                Color.black.opacity(0.32)
                    .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
            }

            if overlay == 4 {
                confirmCardView
            } else if overlay == 5 {
                waitingView
            }
        }
    }

    private var confirmCardView: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(palette.card)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                .demoPlace(
                    x: GuideDemoSyncMetrics.confirmCard.minX,
                    y: GuideDemoSyncMetrics.confirmCard.minY,
                    width: GuideDemoSyncMetrics.confirmCard.width,
                    height: GuideDemoSyncMetrics.confirmCard.height
                )

            Image(systemName: "iphone.and.arrow.forward")
                .font(.system(size: GuideDemoUI.confirmIcon, weight: .regular))
                .foregroundStyle(accentColor)
                .frame(width: 150, height: 16, alignment: .center)
                .offset(x: 25, y: 120)

            Text(guideDemoPeerName)
                .font(.system(size: GuideDemoUI.rowTitle, weight: .semibold))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .demoPlace(x: 24, y: 140, width: 152, height: 12, alignment: .center)

            Text("sync_confirm_pair_caption".localized)
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .demoPlace(x: 24, y: 154, width: 152, height: 10, alignment: .center)

            Text(deviceIDLines)
                .font(.system(size: GuideDemoUI.deviceID, design: .monospaced))
                .foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: 148, height: 34, alignment: .center)
                .background(
                    RoundedRectangle(cornerRadius: GuideDemoUI.radiusIcon, style: .continuous)
                        .fill(palette.field)
                )
                .offset(x: 26, y: 170)

            Text("sync_source_qr".localized)
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .demoPlace(x: 24, y: 212, width: 152, height: 10, alignment: .center)

            Text("sync_confirm_pair".localized)
                .font(.system(size: GuideDemoUI.chipLabel, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: GuideDemoSyncMetrics.confirmButton.width, height: GuideDemoSyncMetrics.confirmButton.height, alignment: .center)
                .background(
                    RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                        .fill(accentColor)
                )
                .offset(x: GuideDemoSyncMetrics.confirmButton.minX, y: GuideDemoSyncMetrics.confirmButton.minY)
        }
    }

    private var waitingView: some View {
        ZStack(alignment: .topLeading) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.system(size: GuideDemoUI.successIcon, weight: .regular))
                .foregroundStyle(accentColor)
                .demoPlace(x: 88, y: 170, width: 24, height: 26, alignment: .center)

            ProgressView()
                .progressViewStyle(.circular)
                .scaleEffect(0.6)
                .demoPlace(x: 92, y: 202, width: 16, height: 16, alignment: .center)

            Text("sync_connect_waiting_approval".localized)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .demoPlace(x: 16, y: 222, width: 168, height: 10, alignment: .center)
        }
    }

    // MARK: 成功

    private var success: some View {
        ZStack(alignment: .topLeading) {
            Image(systemName: "chevron.left")
                .font(.system(size: GuideDemoUI.backIcon, weight: .semibold))
                .foregroundStyle(palette.primary)
                .demoPlace(x: 12, y: 18, width: 12, height: 12, alignment: .center)

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: GuideDemoUI.successIcon, weight: .regular))
                .foregroundStyle(.green)
                .demoPlace(x: 87, y: 138, width: 26, height: 28, alignment: .center)

            Text("sync_connect_paired_title".localized)
                .font(.system(size: GuideDemoUI.navTitle, weight: .semibold))
                .foregroundStyle(palette.primary)
                .demoPlace(x: 16, y: 176, width: 168, height: 12, alignment: .center)

            Text("sync_connect_paired_message".localized(with: guideDemoPeerName))
                .font(.system(size: GuideDemoUI.hint))
                .foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .demoPlace(x: 16, y: 194, width: 168, height: 22, alignment: .center)
        }
    }

    private var deviceIDLines: String {
        let groups = guideDemoDeviceID.split(separator: "-")
        guard groups.count == 8 else { return guideDemoDeviceID }
        let first = groups[0 ..< 4].joined(separator: "-")
        let second = groups[4 ..< 8].joined(separator: "-")
        return first + "\n" + second
    }
}

// MARK: - 同步结果

struct GuideDemoSyncResultPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    private var palette: GuideDemoPalette { .light }
    private var scroll: CGFloat { flow.syncScroll }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)

            ZStack(alignment: .topLeading) {
                content
            }
            .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height - GuideDemoUI.navHeight, alignment: .topLeading)
            .offset(y: GuideDemoUI.navHeight - scroll)
            .clipped()

            Rectangle()
                .fill(palette.background)
                .frame(width: DemoPhoneMetrics.width, height: GuideDemoUI.navHeight)
                .opacity(0.96)

            GuideDemoNavBar(
                title: "sync_settings".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    private var content: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoSectionHeader(text: "sync_passive_section".localized, palette: palette, y: 0)
            GuideDemoCardBackground(palette: palette, y: 10, height: 34)
            HStack(spacing: DesignTokens.space6) {
                Image(systemName: "wifi")
                    .font(.system(size: GuideDemoUI.iconSmall, weight: .semibold))
                    .foregroundStyle(.green)
                Text("sync_passive_state_connected".localized(with: guideDemoPeerName))
                    .font(.system(size: GuideDemoUI.tiny))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, GuideDemoUI.cardPad)
            .frame(width: GuideDemoUI.contentWidth, height: 34)
            .offset(x: GuideDemoUI.pagePad, y: 10)

            GuideDemoSectionHeader(text: "sync_run_data_section".localized, palette: palette, y: GuideDemoSyncMetrics.dataHeaderY)
            GuideDemoCardBackground(palette: palette, y: GuideDemoSyncMetrics.dataCardY, height: 154)

            ForEach(0 ..< 4, id: \.self) { index in
                countRow(index)
            }
            ForEach(0 ..< 2, id: \.self) { index in
                gapRow(index)
            }

            if let expanded = flow.expandedGap {
                Text(explanation(for: expanded))
                    .font(.system(size: GuideDemoUI.tiny))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(3)
                    .demoPlace(x: GuideDemoUI.pagePad + GuideDemoUI.cardPad, y: GuideDemoSyncMetrics.hintTop, width: GuideDemoUI.contentWidth - GuideDemoUI.cardPad * 2, height: 24)
            }

            GuideDemoSectionHeader(text: "sync_this_device_section".localized, palette: palette, y: 230)
            GuideDemoCardBackground(palette: palette, y: 242, height: 44)
            valueRow(label: "sync_device_name".localized, value: guideDemoLocalName, y: 242)
            valueRow(
                label: "sync_this_device".localized,
                value: "sync_device_id_short".localized(with: guideDemoShortID),
                y: 242 + GuideDemoUI.rowHeight
            )

            GuideDemoSectionHeader(text: "sync_paired_hosts".localized, palette: palette, y: 296)
            GuideDemoCardBackground(palette: palette, y: 308, height: 26)
            Text("sync_no_paired_hosts".localized)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.secondary)
                .demoPlace(x: GuideDemoUI.pagePad + GuideDemoUI.cardPad, y: 308, width: GuideDemoUI.contentWidth - GuideDemoUI.cardPad * 2, height: 26)

            GuideDemoSectionHeader(text: "sync_add_host".localized, palette: palette, y: 344)
            GuideDemoCardBackground(palette: palette, y: 356, height: GuideDemoUI.rowHeight)
            GuideDemoCategoryRow(
                icon: "plus.circle",
                title: "sync_add_host".localized,
                tint: accentColor,
                palette: palette
            )
            .demoPlace(x: GuideDemoUI.pagePad, y: 356, width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)

            Text(SyncEntityOutcomeDisclosure.breakdownTitleKey.localized)
                .font(.system(size: GuideDemoUI.hint))
                .foregroundStyle(step >= 4 ? accentColor : palette.secondary)
                .demoPlace(x: GuideDemoUI.pagePad + GuideDemoUI.cardPad, y: 388, width: GuideDemoUI.contentWidth, height: 10)
        }
    }

    private func countRow(_ index: Int) -> some View {
        let labels = [
            "sync_run_data_result_applied",
            "sync_run_data_result_pending",
            "sync_run_data_result_sent",
            "sync_run_data_result_skipped",
        ]
        let color = index == 1 ? Color.orange : (index == 3 ? palette.secondary : palette.primary)
        return HStack(spacing: DesignTokens.space6) {
            Text(labels[index].localized)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(color)
            Spacer(minLength: DesignTokens.space0)
            Text("\(flow.counts[index])")
                .font(.system(size: GuideDemoUI.number, weight: .semibold))
                .foregroundStyle(color)
                .monospacedDigit()
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(width: GuideDemoUI.contentWidth, height: GuideDemoSyncMetrics.dataRowHeight)
        .offset(
            x: GuideDemoUI.pagePad,
            y: GuideDemoSyncMetrics.dataCardY + CGFloat(index) * GuideDemoSyncMetrics.dataRowHeight
        )
    }

    private func gapRow(_ index: Int) -> some View {
        let label = index == 0
            ? "sync_run_data_result_unresolved".localized
            : "sync_run_data_skipped_parent".localized
        let count = index == 0 ? 2 : 1
        return VStack(alignment: .leading, spacing: DesignTokens.space2) {
            HStack(spacing: DesignTokens.space6) {
                Text(label)
                    .font(.system(size: GuideDemoUI.rowSubtitle))
                    .foregroundStyle(.orange)
                Spacer(minLength: DesignTokens.space0)
                Text("\(count)")
                    .font(.system(size: GuideDemoUI.number, weight: .semibold))
                    .foregroundStyle(.orange)
                    .monospacedDigit()
            }
            Text(index == 0 ? "sync_run_data_unresolved_hint".localized(with: count) : "sync_run_data_skipped_parent_hint".localized(with: count))
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(width: GuideDemoUI.contentWidth, height: GuideDemoSyncMetrics.gapRowHeight, alignment: .topLeading)
        .opacity(step >= 2 ? 1 : 0)
        .offset(
            x: GuideDemoUI.pagePad,
            y: GuideDemoSyncMetrics.gapTop + CGFloat(index) * GuideDemoSyncMetrics.gapRowHeight
        )
    }

    private func valueRow(label: String, value: String, y: CGFloat) -> some View {
        HStack(spacing: DesignTokens.space6) {
            Text(label)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.primary)
            Spacer(minLength: DesignTokens.space0)
            Text(value)
                .font(.system(size: GuideDemoUI.rowSubtitle))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)
        .offset(x: GuideDemoUI.pagePad, y: y)
    }

    /// 每个计数行 / 缺口行对应的说明（不造新 key：无专属 hint 的行用同区说明与 footer）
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
