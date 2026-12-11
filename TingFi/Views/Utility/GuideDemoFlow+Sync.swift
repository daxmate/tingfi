//
//  GuideDemoFlow+Sync.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示步骤机：同步 / 配对 / 结果页族）
//
//  与 GuideDemoFlow.swift 同族：那个文件保留步骤机 / 状态 / 页面分派入口，
//  这里只放「目标页属于同步家族」的步骤逻辑——点按判定与进入步骤的副作用。
//  页面渲染在 GuideDemoSyncScreens.swift（GuideDemoSyncPairingPage / GuideDemoSyncResultPage）。
//  归组规则：按「目标页面归属」放置；设置 → 同步 这类入口归「同步」目标页所在文件。
//

import SwiftUI

extension GuideDemoFlow {
    // MARK: 点按（配对）

    /// 分片：跨文件可见（原 private）
    func tapSyncPairing(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoSettingsRootMetrics.row(2).contains(point) { go(to: 1) }
        case 1:
            if GuideDemoSyncMetrics.addHostRow.contains(point) { go(to: 2) }
        case 2:
            if GuideDemoSyncMetrics.addHostOption(0).contains(point) { go(to: 3) }
        case 3:
            // 扫到了
            go(to: 4)
        case 4:
            if GuideDemoSyncMetrics.confirmButton.contains(point) { go(to: 5) }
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
        switch step {
        case 0:
            // 点「数据」区任何位置（导航栏以下）即滚过去
            if point.y > GuideDemoUI.navHeight { go(to: 1) }
        case 1, 2, 3:
            if let index = GuideDemoSyncMetrics.dataRowIndex(at: point, scroll: syncScroll) {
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
            animateScroll(to: GuideDemoSyncMetrics.scrolledOffset)
            animateCounts()
        } else if target == 3 {
            expandedGap = 4
        }
    }
}
