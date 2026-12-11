//
//  GuideDemoFlow+Settings.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示步骤机：设置根 / 音频 / EQ / 外观页族）
//
//  与 GuideDemoFlow.swift 同族：那个文件保留步骤机 / 状态 / 页面分派入口，
//  这里只放「目标页属于设置家族」的步骤逻辑——点按判定、EQ 滑杆拖拽与进入步骤的副作用。
//  页面渲染在 GuideDemoSettingsScreens.swift（GuideDemoEQPage / GuideDemoAppearancePage）。
//
//  2026-12-11 批 C：命中一律用「真机 pt」。外壳手势给的是 200×434 沙盒坐标，
//  在本分片入口用 DemoPhoneMetrics.canvasPoint 换算一次，之后只对照真机 pt 命中表。
//

import SwiftUI

extension GuideDemoFlow {
    // MARK: 拖拽改值

    /// 拖拽改值：只有「自定义 10 段」的 1 kHz 滑杆可拖（真实编辑器也是拖动实时生效）
    func dragChanged(at start: CGPoint, to point: CGPoint) {
        guard hasInteracted, kind == .eqSettings, step == 4, pushFrom == nil else { return }
        let startPoint = DemoPhoneMetrics.canvasPoint(start)
        let row = GuideDemoSettingsLayout.eqGainSliderRow
        guard row.contains(startPoint) else { return }
        let current = DemoPhoneMetrics.canvasPoint(point)
        let ratio = min(1, max(0, (current.x - row.minX) / row.width))
        let range = GuideDemoSettingsLayout.eqGainRange
        let raw = range.lowerBound + Double(ratio) * (range.upperBound - range.lowerBound)
        eqGain1k = (raw * 2).rounded() / 2
    }

    // MARK: 点按（EQ）

    func tapEQ(at point: CGPoint) {
        let point = DemoPhoneMetrics.canvasPoint(point)
        switch step {
        case 0:
            if GuideDemoSettingsHit.rootRow(1).contains(point) { go(to: 1) }
        case 1:
            if GuideDemoSettingsHit.audioEQRow.contains(point) { go(to: 2) }
        case 2:
            if GuideDemoSettingsHit.eqToggleRow.contains(point) {
                eqEnabled.toggle()
                return
            }
            if let index = GuideDemoSettingsHit.eqChipIndex(at: point, in: settingsHits) {
                if isCustomChip(index) {
                    go(to: 4)
                } else {
                    selectBuiltinPreset(index)
                }
            }
        case 3:
            if GuideDemoSettingsHit.eqToggleRow.contains(point) {
                eqEnabled.toggle()
                return
            }
            if let index = GuideDemoSettingsHit.eqChipIndex(at: point, in: settingsHits), isCustomChip(index) {
                go(to: 4)
            }
        case 4:
            // 自定义页顶栏的 Done（外壳共享返回区之外的部分也要认）
            if GuideDemoSettingsLayout.navLeadingRect.contains(point) { back() }
        default:
            break
        }
    }

    /// 选内置预设：写进演示状态并进入「已开启」那一步（选预设自动开 EQ 的联动在 applyEQEffects 里）
    private func selectBuiltinPreset(_ index: Int) {
        eqPreset = EQPresetChipGrid.builtinPresets[index].key
        go(to: 3)
    }

    private func isCustomChip(_ index: Int) -> Bool {
        EQPresetChipGrid.builtinPresets[index].key == BuiltinEQPresets.customKey
    }

    // MARK: 点按（外观）

    func tapAppearance(at point: CGPoint) {
        let point = DemoPhoneMetrics.canvasPoint(point)
        switch step {
        case 0:
            if GuideDemoSettingsHit.rootRow(0).contains(point) { go(to: 1) }
        default:
            // 演示只讲「强制深色」：该页其余开关都是静态说明，命中取开关区整段（行高由 Form 决定）
            if GuideDemoSettingsLayout.appearanceToggleZone.contains(point) {
                dark.toggle()
                let target = dark ? 2 : 3
                if step != target { go(to: target) }
            }
        }
    }

    // MARK: 进入步骤时的状态（EQ / 外观）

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

    func applyAppearanceEffects(_ target: Int) {
        guard kind == .appearance else { return }
        dark = target == 2
    }
}
