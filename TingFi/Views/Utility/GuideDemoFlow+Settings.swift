//
//  GuideDemoFlow+Settings.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示步骤机：设置根 / 音频 / EQ / 外观页族）
//
//  与 GuideDemoFlow.swift 同族：那个文件保留步骤机 / 状态 / 页面分派入口，
//  这里只放「目标页属于设置家族」的步骤逻辑——点按判定、EQ 滑杆拖拽与进入步骤的副作用。
//  页面渲染在 GuideDemoSettingsScreens.swift（GuideDemoEQPage / GuideDemoAppearancePage）。
//  归组规则：按「目标页面归属」放置；跨家入口（如 设置 → 同步）归目标页所在文件。
//

import SwiftUI

extension GuideDemoFlow {
    // MARK: 拖拽改值

    /// 拖拽改值：只有「自定义 10 段」的 1 kHz 滑杆可拖（真实编辑器也是拖动实时生效）
    /// 分片：跨文件可见（原在 GuideDemoFlow.swift 主体）
    func dragChanged(at start: CGPoint, to point: CGPoint) {
        guard hasInteracted, kind == .eqSettings, step == 4, pushFrom == nil else { return }
        let row = GuideDemoSettingsMetrics.eqGainSliderRow
        guard row.contains(start) else { return }
        let ratio = min(1, max(0, (point.x - row.minX) / row.width))
        let range = GuideDemoSettingsMetrics.eqGainRange
        let raw = range.lowerBound + Double(ratio) * (range.upperBound - range.lowerBound)
        eqGain1k = (raw * 2).rounded() / 2
    }

    // MARK: 点按（EQ）

    /// 分片：跨文件可见（原 private）
    func tapEQ(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoSettingsRootMetrics.row(1).contains(point) { go(to: 1) }
        case 1:
            if GuideDemoSettingsMetrics.eqEntryRow.contains(point) { go(to: 2) }
        case 2:
            if GuideDemoSettingsMetrics.eqToggleRow.contains(point) {
                eqEnabled.toggle()
                return
            }
            if let index = GuideDemoSettingsMetrics.eqChipIndex(at: point) {
                if index == GuideDemoSettingsMetrics.eqCustomChip {
                    go(to: 4)
                } else {
                    eqPreset = GuideDemoSettingsMetrics.eqPresets[index].key
                    go(to: 3)
                }
            }
        case 3:
            if GuideDemoSettingsMetrics.eqToggleRow.contains(point) {
                eqEnabled.toggle()
                return
            }
            if GuideDemoSettingsMetrics.eqChipIndex(at: point) == GuideDemoSettingsMetrics.eqCustomChip {
                go(to: 4)
            }
        case 4:
            if GuideDemoSettingsMetrics.eqSheetDone.contains(point) { back() }
        default:
            break
        }
    }

    // MARK: 点按（外观）

    /// 分片：跨文件可见（原 private）
    func tapAppearance(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoSettingsRootMetrics.row(0).contains(point) { go(to: 1) }
        default:
            if GuideDemoSettingsMetrics.darkToggleRow.contains(point) {
                dark.toggle()
                let target = dark ? 2 : 3
                if step != target { go(to: target) }
            }
        }
    }

    // MARK: 进入步骤时的状态（EQ / 外观）

    /// 分片：跨文件可见（原 private）
    func applyEQEffects(_ target: Int) {
        guard kind == .eqSettings else { return }
        switch target {
        case 2:
            eqEnabled = false
            eqPreset = nil
            eqGain1k = 0
        case 3:
            eqEnabled = true
            if eqPreset == nil { eqPreset = "rock" }
        case 4:
            eqEnabled = true
            eqPreset = "custom"
            animateGain(to: 6)
        default:
            break
        }
    }

    /// 分片：跨文件可见（原 private）
    func applyAppearanceEffects(_ target: Int) {
        guard kind == .appearance else { return }
        dark = target == 2
    }
}
