//
//  GuideDemoSyncMetrics.swift
//  TingFi
//
// target: ios-only（帮助页同步演示的排版与命中几何：画布 393×852 真机 pt）
//
//  批 D 口径（2026-12-11）：演示内容按真机 393×852 排版（DemoPhoneCanvas 整体缩放），
//  同步相关页面不再手绘卡片——行内容来自 SyncSettingsSections.swift 的真机组件，
//  这里只给「分段在画布里的位置」。
//
//  唯一来源纪律：**绘制与命中读同一份**。页面视图用这里的 rect 摆放卡片/行，
//  GuideDemoFlow+Sync 用同一份 rect 判定点按，不再在演示文件里写第二套魔数。
//  坐标一律是真机 pt（外壳入口用 DemoPhoneMetrics.canvasPoint 换算一次）。
//

import SwiftUI

/// 同步设置页的分段几何（真机 pt）。
struct DemoSyncSectionLayout {
    /// 区标题（grouped list 的 header）
    let header: CGRect
    /// 卡片底（行们的外框）
    let card: CGRect
    /// 卡内每一行的矩形（顺序 = 绘制顺序）
    let rows: [CGRect]
    /// 区尾说明（footer）
    let footer: CGRect?
    /// 下一段的起点 y
    let nextY: CGFloat
}

/// 同步设置页整页排版（结果页与配对页共用同一套分段）。
struct DemoSyncSettingsPageLayout {
    let passive: DemoSyncSectionLayout
    let data: DemoSyncSectionLayout
    let local: DemoSyncSectionLayout
    let hosts: DemoSyncSectionLayout
    let addHost: DemoSyncSectionLayout
    /// 内容总高（不含导航栏）
    let contentHeight: CGFloat

    /// 可视内容区高度（扣掉导航栏）
    var visibleHeight: CGFloat { DemoPhoneMetrics.canvasHeight - DemoSyncMetrics.navBarHeight }
    /// 滚到底的偏移（负数 = 无需滚动）
    var maxScroll: CGFloat { max(0, contentHeight - visibleHeight) }
}

/// 同步演示的几何常量（真机 pt）。
///
/// 数值来源：iOS 系统 insetGrouped List 的实测口径（行最小 44 / 卡片圆角 10 /
/// 分段左右 16）+ DesignTokens 的间距刻度。改这里就等于改「画布里的同步页」。
enum DemoSyncMetrics {
    static let screenWidth = DemoPhoneMetrics.canvasWidth
    /// 系统 inline 导航栏高度（内容从这里往下开始）
    static let navBarHeight: CGFloat = 44
    /// 分组列表左右边距
    static let pageInset = DesignTokens.space16
    /// 卡片圆角（与 List insetGrouped 一致）
    static let cardRadius = DesignTokens.radius10
    /// 行高（List 行最小高度，真机与演示同一份）
    static let rowHeight = SyncSectionLayout.rowMinHeight
    /// 区标题行高
    static let headerHeight: CGFloat = 20
    /// 区标题与卡片之间
    static let headerGap = DesignTokens.space6
    /// 段与段之间
    static let sectionGap = DesignTokens.space20
    /// 区尾说明行高（两行 caption）
    static let footerHeight: CGFloat = 36
    /// 卡片与区尾说明之间
    static let footerGap = DesignTokens.space6
    /// 页面顶部留白
    static let topInset = DesignTokens.space16
    /// 「接收同步」行高（图标 20 + 两行文字）
    static let passiveRowHeight: CGFloat = 64
    /// 「按实体披露」区标题行高
    static let breakdownTitleHeight: CGFloat = 28
    /// 行内左右缩进（List 行内容距卡片边）
    static let rowInset = DesignTokens.space16

    static var contentWidth: CGFloat { screenWidth - pageInset * 2 }
    /// 卡片内行内容可用宽度
    static var rowContentWidth: CGFloat { contentWidth - rowInset * 2 }

    // MARK: - 分段构造

    static func section(
        top: CGFloat,
        heights: [CGFloat],
        hasFooter: Bool
    ) -> DemoSyncSectionLayout {
        var y = top
        let header = CGRect(x: pageInset, y: y, width: contentWidth, height: headerHeight)
        y += headerHeight + headerGap
        let cardTop = y
        var rows: [CGRect] = []
        for height in heights {
            rows.append(CGRect(x: pageInset, y: y, width: contentWidth, height: height))
            y += height
        }
        let card = CGRect(x: pageInset, y: cardTop, width: contentWidth, height: y - cardTop)
        var footer: CGRect?
        if hasFooter {
            y += footerGap
            footer = CGRect(x: pageInset, y: y, width: contentWidth, height: footerHeight)
            y += footerHeight
        }
        y += sectionGap
        return DemoSyncSectionLayout(header: header, card: card, rows: rows, footer: footer, nextY: y)
    }

    /// 同步设置页整页（结果页 / 配对页同一份；entityRowCount = 按实体披露行数）
    static func settingsPage(entityRowCount: Int = 2) -> DemoSyncSettingsPageLayout {
        let passive = section(top: topInset, heights: [passiveRowHeight], hasFooter: true)

        var dataHeights = Array(repeating: rowHeight, count: 6)
        if entityRowCount > 0 {
            dataHeights.append(breakdownTitleHeight)
            dataHeights.append(contentsOf: Array(repeating: rowHeight, count: entityRowCount))
        }
        let data = section(top: passive.nextY, heights: dataHeights, hasFooter: true)

        let local = section(top: data.nextY, heights: [rowHeight, rowHeight], hasFooter: true)
        let hosts = section(top: local.nextY, heights: [rowHeight], hasFooter: false)
        let addHost = section(top: hosts.nextY, heights: [rowHeight, rowHeight], hasFooter: true)

        return DemoSyncSettingsPageLayout(
            passive: passive,
            data: data,
            local: local,
            hosts: hosts,
            addHost: addHost,
            contentHeight: addHost.nextY
        )
    }

    /// 「同步数据」卡：前 4 行 = 正常计数，后 2 行 = 缺口（与行模型同序）
    static let dataCountRowCount = 4
    static let dataGapRowCount = 2

    /// 数据区第 index 行（0…3 计数 / 4…5 缺口）的内容坐标
    static func dataRowRect(_ index: Int, page: DemoSyncSettingsPageLayout) -> CGRect {
        page.data.rows[index]
    }

    /// 屏幕坐标 → 命中的数据行（0…5）；miss = nil。
    ///
    /// 展开说明画在行内（说明行不新增行高，见 SyncDataSummaryRows 的 minHeight），
    /// 所以排版与展开态无关 —— 绘制与命中仍是同一份 rect。
    static func dataRowIndex(atScreen point: CGPoint, scroll: CGFloat) -> Int? {
        let page = settingsPage()
        let contentPoint = CGPoint(x: point.x, y: point.y - navBarHeight + scroll)
        for index in 0 ..< dataCountRowCount where page.data.rows[index].contains(contentPoint) {
            return index
        }
        for index in 0 ..< dataGapRowCount {
            let rowIndex = dataCountRowCount + index
            if page.data.rows[rowIndex].contains(contentPoint) {
                return rowIndex
            }
        }
        return nil
    }

    /// 配对：同步页里「添加主机」区的扫码行
    static func scanRow(page: DemoSyncSettingsPageLayout) -> CGRect {
        page.addHost.rows[0]
    }

    // MARK: - 扫码 / 确认 / 等待 / 完成

    /// 取景框高度（真机 minHeight 340）
    static let viewfinderHeight: CGFloat = 340
    /// 扫码页提示区上边（取景框底）
    static var hintTop: CGFloat { navBarHeight + viewfinderHeight }
    /// 确认页：标题 + 卡片的外边距
    static let confirmPadding = DesignTokens.space16
    /// 确认页标题行高
    static let confirmTitleHeight: CGFloat = 24
    /// 确认卡的总高（估算：图标行 36 + ID 块 60 + 来源行 18 + 按钮 50 + 三段 12 间距 + 上下 16）
    static let confirmCardHeight: CGFloat = 232
    /// 确认按钮命中带（卡片底部 96pt：真机按钮是 .controlSize(.large) 的 borderedProminent）
    static let confirmButtonZoneHeight: CGFloat = 96

    static var confirmCardRect: CGRect {
        CGRect(
            x: confirmPadding,
            y: navBarHeight + confirmPadding + confirmTitleHeight + DesignTokens.space16,
            width: screenWidth - confirmPadding * 2,
            height: confirmCardHeight
        )
    }

    /// 「确认」点击区：卡片底部一条（含真机按钮的 16pt 内边距）
    static var confirmButtonRect: CGRect {
        let card = confirmCardRect
        return CGRect(
            x: card.minX,
            y: card.maxY - confirmButtonZoneHeight,
            width: card.width,
            height: confirmButtonZoneHeight
        )
    }

    // MARK: - 滚动换算

    /// 外壳动画的滚动量是沙盒 pt（GuideDemoFlow.syncScroll）→ 真机 pt
    static func scrollOffset(_ sandbox: CGFloat) -> CGFloat {
        sandbox / DemoPhoneMetrics.canvasScale
    }
}

// MARK: - 设置根（配对第 0 步：设置 → 同步）

/// 设置根页的卡片与行矩形（真机 pt，**唯一来源**）。
///
/// 同步演示第 0 步的绘制（GuideDemoSyncScreens.settingsCard）与点按命中
/// （GuideDemoFlow+Sync 的 step 0）都读这一份，不再各写一套数字。
///
/// 与设置族「设置根」页（GuideDemoSettingsRootPage → GuideDemoSettingsHit.rootRow）的关系：
/// 那是同一页的另一种外壳——演示自绘顶栏 12 + 48，内容从 60 起；这里是系统内联导航栏
/// （44）+ 16 顶部留白。两份都用 44pt 行高与 10pt 卡片圆角，但行起点由各自外壳决定、
/// 相差 38pt，不能互换：同步演示的点按必须读本类型，设置族页必须读 GuideDemoSettingsLayout。
enum DemoSettingsRootLayout {
    /// 第一段卡片：外观 / 音频 两行
    static let firstCard = DemoSyncMetrics.section(
        top: DemoSyncMetrics.topInset,
        heights: [DemoSyncMetrics.rowHeight, DemoSyncMetrics.rowHeight],
        hasFooter: false
    )

    /// 第二段卡片：同步 一行
    static let syncCard: DemoSyncSectionLayout = DemoSyncMetrics.section(
        top: firstCard.nextY,
        heights: [DemoSyncMetrics.rowHeight],
        hasFooter: false
    )

    /// 「同步」行（配对流程第 0 步的绘制与命中）
    static var syncRow: CGRect { syncCard.rows[0] }
}
