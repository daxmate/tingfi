//
//  GuideDemoSettingsScreens.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「设置 / EQ / 深色」演示页；Mac 不含帮助目录）
//
//  2026-12-11 演示画布改造（批 C）：不再手绘复刻界面，改为「393×852 真机画布 + 真组件」：
//    · 设置根   ← 真机分类行 SettingsCategoryRow（只演 3 行：外观 / 音频 / 同步）
//    · 音频页   ← SettingsLinkRow + DSD 段（真机同款控件）
//    · EQ 页    ← EQPresetChipGrid / EQGlobalGainRow（真机同一份）
//    · 自定义   ← EQGraphicBandsSection（真机编辑器同一份）+ 演示私有 GraphicEQEditorModel
//    · 外观页   ← AppearanceSectionContent（真机同一份），深色靠画布自己的 colorScheme 状态
//  画布整体 allowsHitTesting(false)：点按/拖动仍由外壳 DragGesture → GuideDemoFlow 按坐标判定，
//  命中一律用「真机 pt」（GuideDemoFlow+Settings 入口经 DemoPhoneMetrics.canvasPoint 换算一次）。
//  不注入 PlayerEngine / AppServices / EQManager：预设与增益只是演示状态。
//

import SwiftUI

// MARK: - 画布外壳 / 顶栏 / 分组

/// 设置族页面：真机 393×852 画布（缩放到 200×434），整体不接管手势。
struct GuideDemoSettingsScreen<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        DemoPhoneCanvas {
            content
                .frame(
                    width: DemoPhoneMetrics.canvasWidth,
                    height: DemoPhoneMetrics.canvasHeight,
                    alignment: .topLeading
                )
                .coordinateSpace(name: GuideDemoSettingsCanvasSpace.name)
        }
        .allowsHitTesting(false)
    }
}

/// 演示顶栏：标题 + 左侧返回 / Done + 右侧 Done 文案（真机导航栏同款字号与位置）。
struct DemoSettingsNavBar: View {
    enum Leading {
        case none
        case back
        case done
    }

    let title: String
    let accentColor: Color
    var leading: Leading = .none
    var trailing: String?

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: DesignTokens.font17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, DesignTokens.space64)

            HStack(spacing: DesignTokens.space0) {
                leadingItem
                Spacer(minLength: DesignTokens.space0)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: DesignTokens.font17))
                        .foregroundStyle(accentColor)
                        .frame(height: GuideDemoSettingsLayout.navHeight)
                }
            }
            .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
        }
        .frame(height: GuideDemoSettingsLayout.navHeight)
        .padding(.top, GuideDemoSettingsLayout.navTop)
    }

    @ViewBuilder private var leadingItem: some View {
        switch leading {
        case .none:
            EmptyView()
        case .back:
            Image(systemName: "chevron.left")
                .font(.system(size: DesignTokens.font17, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: GuideDemoSettingsLayout.navLeadingRect.width, height: GuideDemoSettingsLayout.navHeight, alignment: .leading)
        case .done:
            Text(Localized.eqDone)
                .font(.system(size: DesignTokens.font17))
                .foregroundStyle(accentColor)
                .frame(width: GuideDemoSettingsLayout.navLeadingRect.width, height: GuideDemoSettingsLayout.navHeight, alignment: .leading)
        }
    }
}

/// 演示用系统分组：圆角底 + 行分隔（真实分组列表的样子；内容是真组件行）。
struct DemoSettingsGroup<Content: View>: View {
    var topGap: CGFloat = GuideDemoSettingsLayout.groupTopGap
    private let content: Content

    init(topGap: CGFloat = GuideDemoSettingsLayout.groupTopGap, @ViewBuilder content: () -> Content) {
        self.topGap = topGap
        self.content = content()
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            content
        }
        .background(
            RoundedRectangle(cornerRadius: GuideDemoSettingsLayout.groupCorner, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .clipShape(
            RoundedRectangle(cornerRadius: GuideDemoSettingsLayout.groupCorner, style: .continuous)
        )
        .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
        .padding(.top, topGap)
    }
}

/// 演示用段标题（系统分组列表的小号灰字）。
struct DemoSettingsSectionHeader: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: DesignTokens.font13))
            .foregroundStyle(.secondary)
            .padding(.horizontal, GuideDemoSettingsLayout.footnoteInset)
            .padding(.top, GuideDemoSettingsLayout.formSectionSpacing)
            .padding(.bottom, DesignTokens.space6)
    }
}

// MARK: - 设置根（三行真组件；同步演示也复用这一页）

struct GuideDemoSettingsRootPage: View {
    let accentColor: Color

    var body: some View {
        GuideDemoSettingsScreen {
            ZStack(alignment: .topLeading) {
                Color(.systemGroupedBackground)

                VStack(spacing: DesignTokens.space0) {
                    DemoSettingsNavBar(
                        title: Localized.settings,
                        accentColor: accentColor,
                        leading: .none,
                        trailing: Localized.done
                    )

                    DemoSettingsGroup {
                        categoryRow(
                            title: Localized.appearance,
                            systemImage: "paintbrush.fill",
                            tint: .blue
                        )
                        rowDivider
                        categoryRow(
                            title: Localized.audioSettings,
                            systemImage: "waveform",
                            tint: .purple
                        )
                        rowDivider
                        categoryRow(
                            title: "sync_settings".localized,
                            systemImage: "arrow.triangle.2.circlepath",
                            tint: .green
                        )
                    }

                    Spacer(minLength: DesignTokens.space0)
                }
            }
        }
    }

    private func categoryRow(title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: DesignTokens.space8) {
            SettingsCategoryRow(title: title, systemImage: systemImage, tint: tint)
            Spacer(minLength: DesignTokens.space0)
            Image(systemName: "chevron.right")
                .font(.system(size: DesignTokens.font13, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
        .frame(height: GuideDemoSettingsLayout.rowHeight)
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, GuideDemoSettingsLayout.separatorInset)
    }
}

// MARK: - 设置 → 音频 / EQ / 自定义 10 段

struct GuideDemoEQPage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    /// 演示私有的 10 段模型（真机编辑器同一份类型；不接 EQManager、不碰音频链）
    @State private var editorModel = GraphicEQEditorModel(frequencies: BuiltinEQPresets.bands10)

    var body: some View {
        Group {
            switch step {
            case 0:
                GuideDemoSettingsRootPage(accentColor: accentColor)
            case 1:
                audioPage
            case 4:
                customPage
            default:
                eqPage
            }
        }
        .onAppear { editorModel.setGain(flow.eqGain1k, at: GuideDemoSettingsLayout.oneKiloBandIndex) }
        .onChange(of: flow.eqGain1k) { _, gain in
            editorModel.setGain(gain, at: GuideDemoSettingsLayout.oneKiloBandIndex)
        }
    }

    // MARK: 音频页

    private var audioPage: some View {
        GuideDemoSettingsScreen {
            ZStack(alignment: .topLeading) {
                Color(.systemGroupedBackground)

                VStack(spacing: DesignTokens.space0) {
                    DemoSettingsNavBar(
                        title: Localized.audioSettings,
                        accentColor: accentColor,
                        leading: .back
                    )

                    DemoSettingsGroup {
                        linkRow(
                            title: Localized.graphicEqualizer,
                            systemImage: "slider.horizontal.3"
                        )
                        rowDivider
                        linkRow(
                            title: Localized.replayGain,
                            systemImage: "waveform.badge.magnifyingglass"
                        )
                        rowDivider
                        dsdBlock
                    }

                    Spacer(minLength: DesignTokens.space0)
                }
            }
        }
    }

    private func linkRow(title: String, systemImage: String) -> some View {
        HStack(spacing: DesignTokens.space8) {
            SettingsLinkRow(title: title, systemImage: systemImage, tint: .blue)
            Spacer(minLength: DesignTokens.space0)
            Image(systemName: "chevron.right")
                .font(.system(size: DesignTokens.font13, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
        .frame(height: GuideDemoSettingsLayout.rowHeight)
    }

    private var dsdBlock: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            Text(Localized.dsdPlaybackMode)
                .font(.headline)

            Text(Localized.dsdPlaybackModeDescription)
                .font(.caption)
                .foregroundColor(.secondary)

            Picker("", selection: .constant(DSDPlaybackMode.auto)) {
                ForEach(DSDPlaybackMode.allCases, id: \.self) { mode in
                    VStack(alignment: .leading) {
                        Text(mode.displayName)
                            .font(.body)
                    }
                    .tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text(DSDPlaybackMode.auto.description)
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, DesignTokens.space4)
        }
        .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
        .padding(.vertical, DesignTokens.space12)
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, GuideDemoSettingsLayout.separatorInset)
    }

    // MARK: EQ 页

    private var eqPage: some View {
        GuideDemoSettingsScreen {
            ZStack(alignment: .topLeading) {
                Color(.systemGroupedBackground)

                VStack(alignment: .leading, spacing: DesignTokens.space0) {
                    DemoSettingsNavBar(
                        title: Localized.equalizer,
                        accentColor: accentColor,
                        leading: .back
                    )

                    DemoSettingsGroup {
                        HStack(spacing: DesignTokens.space8) {
                            Toggle(Localized.enableEqualizer, isOn: enabledBinding)
                                .tint(accentColor)
                        }
                        .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
                        .frame(height: GuideDemoSettingsLayout.rowHeight)
                    }

                    Text(Localized.enableDisableEqDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, GuideDemoSettingsLayout.footnoteInset)
                        .padding(.top, DesignTokens.space6)

                    DemoSettingsSectionHeader(Localized.presetCommon)

                    EQPresetChipGrid(
                        presets: EQPresetChipGrid.builtinPresets,
                        selectedKey: flow.eqPreset,
                        accentColor: accentColor,
                        onSelect: { _ in }
                    )
                    .guideDemoHitZone(.eqPresetGrid, in: flow.settingsHits)
                    .background(
                        RoundedRectangle(cornerRadius: GuideDemoSettingsLayout.groupCorner, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .padding(.horizontal, GuideDemoSettingsLayout.groupInset)

                    if flow.eqEnabled {
                        DemoSettingsSectionHeader(Localized.globalSettings)
                        DemoSettingsGroup(topGap: DesignTokens.space0) {
                            EQGlobalGainRow(gain: .constant(0), accentColor: accentColor)
                                .padding(.horizontal, GuideDemoSettingsLayout.groupInset)
                                .padding(.vertical, DesignTokens.space8)
                        }
                    }

                    Spacer(minLength: DesignTokens.space0)
                }
            }
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { flow.eqEnabled }, set: { _ in })
    }

    // MARK: 自定义 10 段（sheet）

    private var customPage: some View {
        GuideDemoSettingsScreen {
            ZStack(alignment: .topLeading) {
                Color(.systemGroupedBackground)

                VStack(spacing: DesignTokens.space0) {
                    DemoSettingsNavBar(
                        title: Localized.eqCustomTitle,
                        accentColor: accentColor,
                        leading: .done
                    )

                    Form {
                        EQGraphicBandsSection(
                            model: editorModel,
                            accentColor: accentColor,
                            graphBackground: Color(.secondarySystemBackground),
                            graphHeight: GuideDemoSettingsLayout.eqGraphHeight,
                            onGainsChanged: {}
                        )
                    }
                    .scrollDisabled(true)
                }
            }
        }
    }
}

// MARK: - 外观（强制深色整机翻色）

struct GuideDemoAppearancePage: View {
    let flow: GuideDemoFlow
    let step: Int
    let accentColor: Color

    @State private var minimalistIcons = false
    @State private var playerGlass = true
    @State private var accentKey = IOSAppearance.defaultAccentKey

    var body: some View {
        Group {
            if step == 0 {
                GuideDemoSettingsRootPage(accentColor: accentColor)
            } else {
                appearanceContent
            }
        }
        // 整机翻色用画布自己的配色状态：不动真实 AppearanceResolver / 窗口
        .environment(\.colorScheme, flow.dark ? .dark : .light)
        .animation(.easeInOut(duration: 0.25), value: flow.dark)
    }

    private var appearanceContent: some View {
        GuideDemoSettingsScreen {
            ZStack(alignment: .topLeading) {
                Color(.systemGroupedBackground)

                VStack(spacing: DesignTokens.space0) {
                    DemoSettingsNavBar(
                        title: Localized.appearance,
                        accentColor: accentColor,
                        leading: .back
                    )

                    Form {
                        AppearanceSectionContent(
                            minimalistIcons: $minimalistIcons,
                            forceDark: Binding(get: { flow.dark }, set: { _ in }),
                            playerGlass: $playerGlass,
                            accentKey: $accentKey,
                            onChanged: {},
                            onAccentSelected: { _ in }
                        )
                    }
                    .scrollDisabled(true)
                }
            }
        }
    }
}

// MARK: - 旧几何（媒体库 / 同步批迁移中仍在用，值未改）

enum GuideDemoSettingsRootMetrics {
    static let rowHeight: CGFloat = GuideDemoUI.rowHeight
    static let firstCardY: CGFloat = 42
    static let secondCardY: CGFloat = 96

    /// 0 外观 / 1 音频引擎与解码 / 2 同步（沙盒坐标，供同步演示的步骤判定）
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
    /// 空曲库导入按钮（沙盒坐标；媒体库批迁移前先留这一份）
    static let importButton = CGRect(x: 12, y: 196, width: 176, height: 22)
}
