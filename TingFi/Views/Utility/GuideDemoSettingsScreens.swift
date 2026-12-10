//
//  GuideDemoSettingsScreens.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「设置 / EQ / 深色 / 导入」演示页；Mac 不含帮助目录）
//
//  设置根：外观（蓝）/ 音频引擎与解码（紫）/ 同步（绿）三行。
//  EQ：设置 → 音频引擎与解码 → 图示均衡器 → 选预设自动开启 → 自定义 10 段（recon misc §1）。
//  深色：只有一个布尔开关「强制深色模式」，整机同时翻黑（recon misc §2；iOS 没有三态）。
//  导入：空曲库 → 打开文件 → 正在处理 → 列表多一行 → toast（recon misc §3）。
//

import SwiftUI

// MARK: - 几何

enum GuideDemoSettingsRootMetrics {
    static let rowHeight: CGFloat = GuideDemoUI.rowHeight
    static let firstCardY: CGFloat = 42
    static let secondCardY: CGFloat = 96

    /// 0 外观 / 1 音频引擎与解码 / 2 同步
    static func row(_ index: Int) -> CGRect {
        switch index {
        case 0:
            return CGRect(x: GuideDemoUI.pagePad, y: firstCardY, width: GuideDemoUI.contentWidth, height: rowHeight)
        case 1:
            return CGRect(x: GuideDemoUI.pagePad, y: firstCardY + rowHeight, width: GuideDemoUI.contentWidth, height: rowHeight)
        default:
            return CGRect(x: GuideDemoUI.pagePad, y: secondCardY, width: GuideDemoUI.contentWidth, height: rowHeight)
        }
    }
}

enum GuideDemoSettingsMetrics {
    // 音频页
    static let eqEntryRow = CGRect(x: 8, y: 42, width: 184, height: 22)

    // EQ 页
    static let eqToggleRow = CGRect(x: 8, y: 42, width: 184, height: 22)
    static let chipTop: CGFloat = 84
    static let chipRowGap: CGFloat = 21
    static let chipWidth: CGFloat = 88
    static let chipHeight: CGFloat = 17
    static let eqCustomChip = 7
    static let eqSheetDone = CGRect(x: 0, y: 6, width: 44, height: 28)
    /// 自定义 10 段里 1 kHz 滑杆的可拖区（与 sliderRow(y: 192) 的轨道同一处：x 44…132）
    static let eqGainSliderRow = CGRect(x: 44, y: 188, width: 88, height: 16)
    /// 增益上下限（与真实自定义编辑器一致：±12 dB、step 0.5）
    static let eqGainRange: ClosedRange<Double> = -12 ... 12

    static let eqPresets: [(key: String, titleKey: String)] = [
        ("flat", "preset_flat"),
        ("pop", "preset_pop"),
        ("rock", "preset_rock"),
        ("jazz", "preset_jazz"),
        ("classical", "preset_classical"),
        ("bass", "preset_bass"),
        ("vocal", "preset_vocal"),
        ("custom", "preset_custom"),
    ]

    static func chipRect(_ index: Int) -> CGRect {
        let column = index % 2
        let row = index / 2
        return CGRect(
            x: GuideDemoUI.pagePad + CGFloat(column) * 96,
            y: chipTop + CGFloat(row) * chipRowGap,
            width: chipWidth,
            height: chipHeight
        )
    }

    static func eqChipIndex(at point: CGPoint) -> Int? {
        (0 ..< 8).first { chipRect($0).contains(point) }
    }

    // 外观页
    static let darkToggleRow = CGRect(x: 8, y: 74, width: 184, height: 30)

    // 空曲库
    static let importButton = CGRect(x: 12, y: 196, width: 176, height: 22)
}

// MARK: - 设置根（三个演示共用）

struct GuideDemoSettingsRootPage: View {
    let accentColor: Color

    private var palette: GuideDemoPalette { .light }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)

            GuideDemoNavBar(
                title: "settings".localized,
                accentColor: accentColor,
                palette: palette,
                trailing: "done".localized
            )

            GuideDemoCardBackground(
                palette: palette,
                y: GuideDemoSettingsRootMetrics.firstCardY,
                height: GuideDemoUI.rowHeight * 2
            )
            categoryRow(
                index: 0,
                icon: "paintbrush.fill",
                title: "appearance".localized,
                tint: .blue
            )
            categoryRow(
                index: 1,
                icon: "waveform",
                title: "audio_settings".localized,
                tint: .purple
            )

            GuideDemoCardBackground(
                palette: palette,
                y: GuideDemoSettingsRootMetrics.secondCardY,
                height: GuideDemoUI.rowHeight
            )
            categoryRow(
                index: 2,
                icon: "arrow.triangle.2.circlepath",
                title: "sync_settings".localized,
                tint: .green
            )
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    private func categoryRow(index: Int, icon: String, title: String, tint: Color) -> some View {
        let rect = GuideDemoSettingsRootMetrics.row(index)
        return GuideDemoCategoryRow(icon: icon, title: title, tint: tint, palette: palette)
            .demoPlace(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}

// MARK: - EQ

struct GuideDemoEQPage: View {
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
                audioPage
            case 4:
                customSheet
            default:
                eqPage
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
    }

    // MARK: 音频页

    private var audioPage: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "audio_settings".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            GuideDemoCardBackground(palette: palette, y: GuideDemoSettingsMetrics.eqEntryRow.minY, height: GuideDemoUI.rowHeight)
            GuideDemoCategoryRow(
                icon: "slider.horizontal.3",
                title: "graphic_equalizer".localized,
                tint: .blue,
                palette: palette
            )
            .demoPlace(
                x: GuideDemoSettingsMetrics.eqEntryRow.minX,
                y: GuideDemoSettingsMetrics.eqEntryRow.minY,
                width: GuideDemoSettingsMetrics.eqEntryRow.width,
                height: GuideDemoSettingsMetrics.eqEntryRow.height
            )
        }
    }

    // MARK: EQ 页

    private var eqPage: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "equalizer".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            HStack(spacing: DesignTokens.space6) {
                Text("enable_equalizer".localized)
                    .font(.system(size: GuideDemoUI.rowTitle))
                    .foregroundStyle(palette.primary)
                Spacer(minLength: DesignTokens.space0)
                GuideDemoToggle(on: flow.eqEnabled, accentColor: accentColor)
            }
            .padding(.horizontal, GuideDemoUI.cardPad)
            .frame(width: GuideDemoUI.contentWidth, height: GuideDemoUI.rowHeight)
            .offset(x: GuideDemoUI.pagePad, y: GuideDemoSettingsMetrics.eqToggleRow.minY)

            GuideDemoSectionHeader(text: "preset_common".localized, palette: palette, y: 72)

            ForEach(0 ..< 8, id: \.self) { index in
                chip(index)
            }

            if flow.eqEnabled {
                GuideDemoSectionHeader(text: "global_gain".localized, palette: palette, y: 176)
                gainRow
            }
        }
    }

    private func chip(_ index: Int) -> some View {
        let preset = GuideDemoSettingsMetrics.eqPresets[index]
        let selected = flow.eqPreset == preset.key
        let rect = GuideDemoSettingsMetrics.chipRect(index)
        return Text(preset.titleKey.localized)
            .font(.system(size: GuideDemoUI.chipLabel))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(selected ? Color.white : palette.primary)
            .frame(width: rect.width, height: rect.height, alignment: .center)
            .background(
                RoundedRectangle(cornerRadius: GuideDemoUI.radiusChip, style: .continuous)
                    .fill(selected ? accentColor : palette.card)
            )
            .overlay {
                RoundedRectangle(cornerRadius: GuideDemoUI.radiusChip, style: .continuous)
                    .strokeBorder(selected ? Color.clear : palette.separator, lineWidth: 0.5)
            }
            .offset(x: rect.minX, y: rect.minY)
    }

    private var gainRow: some View {
        HStack(spacing: DesignTokens.space6) {
            Text("global_gain".localized)
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
            Capsule()
                .fill(palette.separator)
                .frame(width: 64, height: 2)
                .overlay(alignment: .center) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 6, height: 6)
                }
            Spacer(minLength: DesignTokens.space0)
            Text("0.0 dB")
                .font(.system(size: GuideDemoUI.tiny, weight: .medium))
                .foregroundStyle(palette.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(width: GuideDemoUI.contentWidth, height: 16)
        .offset(x: GuideDemoUI.pagePad, y: 188)
    }

    // MARK: 自定义 10 段（sheet）

    private var customSheet: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(palette.background)
                .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)

            Text("done".localized)
                .font(.system(size: GuideDemoUI.hint, weight: .medium))
                .foregroundStyle(accentColor)
                .demoPlace(x: 10, y: 10, width: 40, height: 12)

            Text("eq_custom_title".localized)
                .font(.system(size: GuideDemoUI.navTitle, weight: .semibold))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .demoPlace(x: 40, y: 10, width: 120, height: 12, alignment: .center)

            curve
            sliderRow(index: 0, label: "31 Hz", gain: 0, y: 160)
            sliderRow(index: 1, label: "1 kHz", gain: flow.eqGain1k, y: 192)
            sliderRow(index: 2, label: "16 kHz", gain: 0, y: 224)
        }
    }

    private var curve: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(palette.field)
                .frame(width: 184, height: 102)
                .offset(x: 8, y: 44)

            ForEach(0 ..< 3, id: \.self) { index in
                Rectangle()
                    .fill(palette.separator.opacity(0.6))
                    .frame(width: 176, height: 0.5)
                    .offset(x: 12, y: 44 + 25.5 + CGFloat(index) * 25.5)
            }

            curvePath
                .stroke(accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 184, height: 102)
                .offset(x: 8, y: 44)

            ForEach(Array(curveDots.enumerated()), id: \.offset) { _, point in
                Circle()
                    .fill(accentColor)
                    .frame(width: 4, height: 4)
                    .offset(x: point.x - 1, y: point.y - 1)
            }
        }
    }

    private var curveDots: [CGPoint] {
        curvePoints
    }

    private var curvePath: Path {
        var path = Path()
        let points = curvePoints
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        return path
    }

    /// 10 段频点：x 等距，y 以 ±12 dB 为上下限
    private var curvePoints: [CGPoint] {
        var gains = [Double](repeating: 0, count: 10)
        gains[5] = flow.eqGain1k
        return gains.enumerated().map { index, gain in
            let x = 8 + CGFloat(index) * (184 / 9)
            let y = 44 + 51 - CGFloat(gain / 12) * 45
            return CGPoint(x: x, y: y)
        }
    }

    private func sliderRow(index: Int, label: String, gain: Double, y: CGFloat) -> some View {
        let trackX: CGFloat = 44
        let trackWidth: CGFloat = 88
        let factor = CGFloat((gain + 12) / 24)
        return ZStack(alignment: .topLeading) {
            Text(label)
                .font(.system(size: GuideDemoUI.hint))
                .foregroundStyle(palette.secondary)
                .frame(width: 34, height: 14, alignment: .leading)
                .offset(x: 8, y: y)

            Capsule()
                .fill(palette.separator)
                .frame(width: trackWidth, height: 2)
                .offset(x: trackX, y: y + 6)

            Circle()
                .fill(accentColor)
                .frame(width: 6, height: 6)
                .offset(x: trackX + trackWidth * factor - 3, y: y + 4)

            Text(String(format: "%+.1f dB", gain))
                .font(.system(size: GuideDemoUI.hint, weight: .medium))
                .foregroundStyle(palette.primary)
                .monospacedDigit()
                .frame(width: 52, height: 14, alignment: .trailing)
                .offset(x: 136, y: y)
        }
        .frame(width: DemoPhoneMetrics.width, height: 28, alignment: .topLeading)
    }
}

// MARK: - 外观（深色模式）

struct GuideDemoAppearancePage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    private var palette: GuideDemoPalette { flow.dark ? .dark : .light }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoPageBackground(palette: palette, accentColor: accentColor)

            if step == 0 {
                GuideDemoSettingsRootPage(accentColor: accentColor)
            } else {
                appearanceContent
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .clipped()
        .animation(.easeInOut(duration: 0.25), value: flow.dark)
    }

    private var appearanceContent: some View {
        ZStack(alignment: .topLeading) {
            GuideDemoNavBar(
                title: "appearance".localized,
                accentColor: accentColor,
                palette: palette,
                showsBack: true
            )

            toggleRow(
                title: "minimalist_library_icons".localized,
                detail: "use_simple_icons".localized,
                on: false,
                y: 42,
                height: 30
            )
            toggleRow(
                title: "force_dark_mode".localized,
                detail: "override_system_appearance".localized,
                on: flow.dark,
                y: 74,
                height: 30
            )
            toggleRow(
                title: "player_glass_background".localized,
                detail: "player_glass_background_footnote".localized,
                on: true,
                y: 106,
                height: 30
            )

            GuideDemoSectionHeader(text: "accent_color".localized, palette: palette, y: 144)

            ForEach(Array(IOSAppearance.accentPresets.enumerated()), id: \.offset) { index, preset in
                accentCircle(index: index, hex: preset.hex)
            }

            Text("choose_color_theme".localized)
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .lineLimit(2)
                .demoPlace(x: GuideDemoUI.pagePad, y: 214, width: GuideDemoUI.contentWidth, height: 18)
        }
    }

    private func toggleRow(title: String, detail: String, on: Bool, y: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Text(title)
                .font(.system(size: GuideDemoUI.rowTitle))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .frame(width: 140, height: 12, alignment: .leading)
                .offset(x: 2, y: y + 2)

            GuideDemoToggle(on: on, accentColor: accentColor)
                .frame(width: GuideDemoUI.toggleW, height: GuideDemoUI.toggleH)
                .offset(x: 158, y: y + 2)

            Text(detail)
                .font(.system(size: GuideDemoUI.tiny))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .frame(width: GuideDemoUI.contentWidth - 4, height: 9, alignment: .leading)
                .offset(x: 2, y: y + 16)
        }
        .frame(width: GuideDemoUI.contentWidth, height: height, alignment: .topLeading)
        .offset(x: GuideDemoUI.pagePad, y: y)
    }

    private func accentCircle(index: Int, hex: String) -> some View {
        let column = index % 4
        let row = index / 4
        let selected = index == 0
        return ZStack {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 22, height: 22)
                .overlay {
                    Circle()
                        .strokeBorder(selected ? palette.primary : Color.clear, lineWidth: 1.5)
                }
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: GuideDemoUI.iconSmall, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 22, height: 22)
        .offset(x: 20 + CGFloat(column) * 46, y: 158 + CGFloat(row) * 30)
    }
}
