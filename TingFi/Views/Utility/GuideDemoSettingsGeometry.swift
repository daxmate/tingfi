//
//  GuideDemoSettingsGeometry.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示：设置族的画布几何与命中区，真机 pt）
//
//  2026-12-11 演示画布改造（批 C）：从 GuideDemoSettingsScreens 拆出几何，
//  让排版常量、命中表与画布命中登记各自成文件（单文件体积纪律）。
//  口径：画布 = 393×852 真机 pt，外壳手势入口用 DemoPhoneMetrics.canvasPoint 换算一次；
//  本文件所有矩形都是真机 pt，禁止再写 200 宽沙盒坐标。
//

import SwiftUI

// MARK: - 几何（真机 pt / 画布口径）

/// 设置族演示页的排版常量：视图排版与点按命中共用同一份。
enum GuideDemoSettingsLayout {
    /// 顶栏（与外壳共享返回区对齐：GuideDemoChrome.backRect 是沙盒坐标，换算后落在本栏左侧）
    static let navTop: CGFloat = DesignTokens.space12
    static let navHeight: CGFloat = DesignTokens.space48
    /// 页面内容起点（顶栏下沿）
    static var contentTop: CGFloat { navTop + navHeight }
    /// 分组上方留白（对照 iOS 分组列表的首组上边距）
    static let groupTopGap: CGFloat = DesignTokens.space20
    static let groupInset: CGFloat = DesignTokens.space16
    static let groupCorner: CGFloat = DesignTokens.radius10
    /// 列表行标准高度
    static let rowHeight: CGFloat = 44
    /// 分类行图标边长（与真机 SettingsCategoryRow 同一份）
    static let iconSize: CGFloat = 28
    /// 分组内分隔线左缩进：行内边距 + 图标 + 图标与标题间距
    static var separatorInset: CGFloat { groupInset + iconSize + DesignTokens.space12 }
    /// 分组说明（Form footer）左缩进
    static var footnoteInset: CGFloat { groupInset + DesignTokens.space4 }

    /// 顶栏左侧按钮（返回 / Done）命中区：盖住外壳共享返回区（沙盒 2,12,24,24 → 真机 pt）
    static var navLeadingRect: CGRect {
        CGRect(x: groupInset, y: navTop, width: DesignTokens.space64, height: navHeight)
    }

    /// 外观页开关区高度：演示只讲「强制深色」，该页其余开关都是静态说明，命中取整段最稳
    static let appearanceTogglesHeight: CGFloat = 220
    static var appearanceToggleZone: CGRect {
        CGRect(x: 0, y: contentTop, width: DemoPhoneMetrics.canvasWidth, height: appearanceTogglesHeight)
    }

    /// 自定义 10 段：曲线高度（真机 GraphicEQ10BandEditorView 同值）
    static let eqGraphHeight: CGFloat = 200
    /// Form 首组上留白 / 组间留白 / 段标题高度（系统 insetGrouped 口径）
    static let formSectionGap: CGFloat = DesignTokens.space20
    static let formSectionSpacing: CGFloat = DesignTokens.space32
    static let formHeaderHeight: CGFloat = DesignTokens.space20
    /// 1 kHz 是 10 段里的第 6 段（index 5）
    static let oneKiloBandIndex = 5
    /// 10 段增益上下限（与 GraphicEQEditorModel 默认 gainRange 一致：±12 dB、step 0.5）
    static let eqGainRange: ClosedRange<Double> = -12 ... 12

    /// 自定义 10 段里 1 kHz 滑杆行的可拖段（含上下余量，行高由 Form 决定）
    static var eqGainSliderRow: CGRect {
        let rowTop = contentTop + formSectionGap + eqGraphHeight + formSectionSpacing + formHeaderHeight
            + CGFloat(oneKiloBandIndex) * rowHeight
        return CGRect(
            x: 0,
            y: rowTop - DesignTokens.space8,
            width: DemoPhoneMetrics.canvasWidth,
            height: rowHeight + DesignTokens.space16
        )
    }
}

/// 结构固定的命中区（由上面的排版常量直接派生）。
/// 与命中区登记表同为主线程状态（点按判定在外壳手势里跑）。
@MainActor
enum GuideDemoSettingsHit {
    /// 设置根第 index 行（0 外观 / 1 音频 / 2 同步）
    static func rootRow(_ index: Int) -> CGRect {
        CGRect(
            x: GuideDemoSettingsLayout.groupInset,
            y: GuideDemoSettingsLayout.contentTop
                + GuideDemoSettingsLayout.groupTopGap
                + CGFloat(index) * GuideDemoSettingsLayout.rowHeight,
            width: DemoPhoneMetrics.canvasWidth - GuideDemoSettingsLayout.groupInset * 2,
            height: GuideDemoSettingsLayout.rowHeight
        )
    }

    /// 音频页「图示均衡器」行（分组首行）
    static var audioEQRow: CGRect { rootRow(0) }
    /// EQ 页「启用均衡器」行（分组首行）
    static var eqToggleRow: CGRect { rootRow(0) }
}

// MARK: - 命中区登记（系统决定行高的部件）

/// 演示画布内的命中区槽位
enum GuideDemoSettingsHitSlot: Hashable {
    /// 预设 chip 网格（chip 高度由系统字体决定，按实际 frame 换算）
    case eqPresetGrid
}

/// 画布坐标命名空间：页面左上角 = 画布原点（真机 pt）。
enum GuideDemoSettingsCanvasSpace {
    static let name = "tingfi.guideDemo.settingsCanvas"
}

/// 命中区登记表：视图把真组件在画布坐标系里的实际 frame 记进来，外壳按同一坐标判定。
/// 实例由 GuideDemoFlow 持有并按参数下发（视图层不直连单例，见 ViewSharedSingletonContractTests）。
@MainActor
final class GuideDemoSettingsHitMap {
    private var frames: [GuideDemoSettingsHitSlot: CGRect] = [:]

    func frame(_ slot: GuideDemoSettingsHitSlot) -> CGRect? {
        frames[slot]
    }

    func update(_ slot: GuideDemoSettingsHitSlot, frame: CGRect) {
        frames[slot] = frame
    }
}

extension View {
    /// 把视图在画布坐标系里的 frame 登记成命中区（绘制与命中同源）。
    /// map 来自 GuideDemoFlow（每份演示状态各一份命中表，不共用全局单例）。
    func guideDemoHitZone(_ slot: GuideDemoSettingsHitSlot, in map: GuideDemoSettingsHitMap) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        map.update(
                            slot,
                            frame: proxy.frame(in: .named(GuideDemoSettingsCanvasSpace.name))
                        )
                    }
                    .onChange(of: proxy.frame(in: .named(GuideDemoSettingsCanvasSpace.name))) { _, frame in
                        map.update(slot, frame: frame)
                    }
            }
        )
    }
}

extension GuideDemoSettingsHit {
    /// 预设 chip 命中矩形：由网格实际 frame + 组件自身的列数/间距/行数换算。
    static func eqChipRect(_ index: Int, grid: CGRect) -> CGRect {
        let presets = EQPresetChipGrid.builtinPresets
        let columns = EQPresetChipGrid.columnCount
        let rows = (presets.count + columns - 1) / columns
        let chipWidth = (grid.width - EQPresetChipGrid.columnSpacing * CGFloat(columns - 1)) / CGFloat(columns)
        let chipHeight = (grid.height - DesignTokens.space4 * 2 - EQPresetChipGrid.rowSpacing * CGFloat(rows - 1))
            / CGFloat(rows)
        let column = index % columns
        let row = index / columns
        return CGRect(
            x: grid.minX + CGFloat(column) * (chipWidth + EQPresetChipGrid.columnSpacing),
            y: grid.minY + DesignTokens.space4 + CGFloat(row) * (chipHeight + EQPresetChipGrid.rowSpacing),
            width: chipWidth,
            height: chipHeight
        )
    }

    /// 命中的预设 chip 序号（0…7；7 = 自定义）
    static func eqChipIndex(at point: CGPoint, in map: GuideDemoSettingsHitMap) -> Int? {
        guard let grid = map.frame(.eqPresetGrid) else { return nil }
        let count = EQPresetChipGrid.builtinPresets.count
        return (0 ..< count).first { eqChipRect($0, grid: grid).contains(point) }
    }
}
