//
//  MacWindowRestorationPolicy.swift
//  TingFi
//  TingFiMac target only.
//
//  窗口状态恢复（AppKit persistent UI）的纯策略 + 唯一落地入口。
//
//  为什么需要（2026-12-07 实测）：播放态 vmmap 里稳定存在一个 13.0MB 的 `Malloc Large` 块，
//  malloc_history 的起点落在
//  `NSPersistentUIWindowSnapshotter captureAndWriteSnapshotForWindowNumber:` ——
//  即 AppKit 为「可恢复窗口」周期性拍的位图。带 `-ApplePersistenceIgnoreState YES` 启动后
//  该块依旧存在（不是读回旧状态，而是运行期持续拍）。
//
//  实测默认值（见 MacWindowRestorationPolicyTests）：带标题栏窗口 `isRestorable == true`，
//  无边框窗口与无边框 NSPanel 均为 false。所以只需关掉带标题栏窗口的可恢复性即可根除快照；
//  迷你窗 / 歌词窗 / 桌面浮窗（无边框 NSPanel）**一个属性都不动**，既有行为零变化。
//

import AppKit

/// 窗口可恢复性策略（纯逻辑，不读 AppKit 全局状态，单测可直接跑）。
enum MacWindowRestorationPolicy {
    /// 判定所需的窗口特征 —— 只由这三项决定结论，由调用方从真实窗口拍平。
    struct Traits: Equatable {
        var isPanel: Bool
        var isMainWindow: Bool
        var hasTitleBar: Bool
    }

    enum Decision: Equatable {
        /// 保持 AppKit 默认（无边框浮层默认就不可恢复，不需要写任何属性）。
        case keepSystemDefault
        /// 显式关闭：`isRestorable = false` + `restorationClass = nil`。
        case disableRestoration
    }

    /// 口径按优先级排列，先命中先返回。
    static func decision(for traits: Traits) -> Decision {
        // 无边框面板（迷你 / 歌词 / 桌面浮窗）：默认 isRestorable == false，不会被拍快照。
        // 保持默认 = 完全不碰这些窗口（硬约束：不改变浮层既有行为）。
        if traits.isPanel, !traits.hasTitleBar { return .keepSystemDefault }
        // 带标题栏窗口（主窗、设置窗等）：默认 isRestorable == true，正是 13MB 位图的来源。
        if traits.hasTitleBar { return .disableRestoration }
        // 主窗即使没有标题栏也要关（防御：整窗玻璃会动 styleMask，将来可能改成无边框）。
        if traits.isMainWindow { return .disableRestoration }
        return .keepSystemDefault
    }

    static func shouldDisableRestoration(for traits: Traits) -> Bool {
        decision(for: traits) == .disableRestoration
    }
}

/// 策略的 AppKit 落地（全仓唯一写入点，幂等）。
@MainActor
enum MacWindowRestorationApplicator {
    /// `NSWindow` → 策略输入。主窗判定由调用方注入（走 `MacMainWindowResolver`），
    /// 本类型不枚举窗口、不做身份判断。
    static func traits(for window: NSWindow, isMainWindow: Bool) -> MacWindowRestorationPolicy.Traits {
        MacWindowRestorationPolicy.Traits(
            isPanel: window is NSPanel,
            isMainWindow: isMainWindow,
            hasTitleBar: window.styleMask.contains(.titled)
        )
    }

    /// 应用策略；返回是否真的改动了窗口（重复调用返回 false，保证幂等）。
    @discardableResult
    static func apply(to window: NSWindow, isMainWindow: Bool) -> Bool {
        guard MacWindowRestorationPolicy.shouldDisableRestoration(
            for: traits(for: window, isMainWindow: isMainWindow)
        ) else { return false }

        var changed = false
        if window.isRestorable {
            window.isRestorable = false
            changed = true
        }
        if window.restorationClass != nil {
            window.restorationClass = nil
            changed = true
        }
        return changed
    }
}
