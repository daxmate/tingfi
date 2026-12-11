//
//  GuideDemoFlow+Sync.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示步骤机：同步 / 配对 / 结果页族）
//
//  与 GuideDemoFlow.swift 同族：那个文件保留步骤机 / 状态 / 页面分派入口，
//  这里只放「目标页属于同步家族」的步骤逻辑——点按判定与进入步骤的副作用。
//  页面渲染在 GuideDemoSyncScreens.swift（真机组件 + 393×852 画布）。
//
//  口径（画布批 0 立）：命中判定一律用**真机 pt**；外壳手势给的沙盒坐标
//  （200×434）在这里用 DemoPhoneMetrics.canvasPoint 换算一次，之后不再混用。
//  命中矩形与页面绘制同源：都读 GuideDemoSyncMetrics.swift。
//

import SwiftUI

extension GuideDemoFlow {
    // MARK: 点按（配对）

    /// 分片：跨文件可见（原 private）
    func tapSyncPairing(at point: CGPoint) {
        let pt = DemoPhoneMetrics.canvasPoint(point)
        switch step {
        case 0:
            // 设置根 → 同步
            if DemoSyncMetrics.settingsRootSyncRow.contains(pt) { go(to: 1) }
        case 1:
            // 同步页 → 滚到「添加主机」区
            go(to: 2)
        case 2:
            // 点「扫码」行 → 扫码页（同一次排版函数给出的 rect，滚到底的偏移）
            let layout = DemoSyncMetrics.settingsPage()
            let row = DemoSyncMetrics.scanRow(page: layout)
                .offsetBy(dx: 0, dy: DemoSyncMetrics.navBarHeight - layout.maxScroll)
            if row.contains(pt) { go(to: 3) }
        case 3:
            // 扫到了
            go(to: 4)
        case 4:
            if DemoSyncMetrics.confirmButtonRect.contains(pt) { go(to: 5) }
        case 5:
            // Mac 批准了
            go(to: 6)
        default:
            break
        }
    }

    // MARK: 点按（结果）

    /// 分片：跨文件可见（原 private）
    func tapSyncResult(at point: CGPoint) {
        let pt = DemoPhoneMetrics.canvasPoint(point)
        switch step {
        case 0:
            // 点导航栏以下任何位置即滚到「同步数据」区
            if pt.y > DemoSyncMetrics.navBarHeight { go(to: 1) }
        case 1, 2, 3:
            let scroll = DemoSyncMetrics.scrollOffset(syncScroll)
            if let index = DemoSyncMetrics.dataRowIndex(atScreen: pt, scroll: scroll) {
                expandedGap = index == expandedGap ? nil : index
            }
        default:
            break
        }
    }

    // MARK: 进入步骤时的状态（结果）

    /// 分片：跨文件可见（原 private）
    func applySyncEffects(_ target: Int) {
        guard kind == .syncResult else { return }
        if target == 1 {
            expandedGap = nil
            animateScroll(to: GuideDemoSyncScrollTarget)
            animateCounts()
        } else if target == 3 {
            expandedGap = 4
        }
    }
}

/// 结果页的滚动目标（沙盒 pt；真机 pt = 除以 canvasScale ≈ 90）。
/// 与页面排版同源：够把「同步数据」区顶到导航栏下方，且不超过 maxScroll。
private let GuideDemoSyncScrollTarget: CGFloat = 46
