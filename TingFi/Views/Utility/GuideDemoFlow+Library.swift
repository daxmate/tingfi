//
//  GuideDemoFlow+Library.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示步骤机：媒体库 / 歌单 / 智能歌单 / 导入页族）
//
//  与 GuideDemoFlow.swift 同族：那个文件保留步骤机 / 状态 / 页面分派入口，
//  这里只放「目标页属于媒体库家族」的步骤逻辑——点按判定与进入步骤的副作用。
//  页面渲染在 GuideDemoLibraryScreens.swift（GuideDemoLibraryPage / GuideDemoImportPage）。
//  归组规则：按「目标页面归属」放置；跨家入口（如 设置 → 同步）归目标页所在文件。
//
//  坐标口径（画布批 0 立）：外壳手势给的是 200×434 沙盒坐标，**入口处换算一次**
//  （DemoPhoneMetrics.canvasPoint），之后全部按真机 pt 判定；命中表 GuideDemoLibraryMetrics
//  与画布内真组件的排版读同一组常量。
//

import SwiftUI

extension GuideDemoFlow {
    // MARK: 点按（智能歌单）

    /// 分片：跨文件可见（原 private）
    func tapSmartLibrary(at point: CGPoint) {
        let point = DemoPhoneMetrics.canvasPoint(point)
        if step > 0, GuideDemoLibraryMetrics.backRect.contains(point) {
            back()
            return
        }
        switch step {
        case 0:
            if GuideDemoLibraryMetrics.homeRow(2).contains(point) { go(to: 1) }
        case 1:
            if let index = GuideDemoLibraryMetrics.smartCardIndex(at: point) {
                smartSelection = index
                go(to: 2)
            }
        default:
            break
        }
    }

    // MARK: 点按（导入）

    /// 分片：跨文件可见（原 private）
    func tapImportFiles(at point: CGPoint) {
        let point = DemoPhoneMetrics.canvasPoint(point)
        switch step {
        case 0:
            if GuideDemoLibraryMetrics.importButtonBand.contains(point) { go(to: 1) }
        case 1:
            // 处理完：点一下即看结果 toast（自动演示会自己走到这一步）
            go(to: 2)
        default:
            break
        }
    }

    // MARK: 进入步骤时的状态（导入）

    /// 分片：跨文件可见（原 private）
    func applyLibraryEffects(_ target: Int) {
        guard kind == .importFiles else { return }
        processing = target >= 1
        if target == 2 {
            showToast(
                DemoToast(
                    text: "import_result_added_one".localized,
                    icon: "plus.circle.fill",
                    isSuccess: true
                ),
                duration: 1.2
            )
        }
    }
}
