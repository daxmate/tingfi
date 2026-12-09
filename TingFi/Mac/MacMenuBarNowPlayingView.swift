//
//  MacMenuBarNowPlayingView.swift
//  TingFi
//
//  菜单栏常驻播放面板（2026-12-08 D1；2026-12-09 改为桌面迷你播放器同款卡片，TingFiMac target only）。
//
//  形态（用户 2026-12-09 定）：与桌面迷你播放器同一视觉与交互 —— 封面 + 标题/歌手 +
//  进度滑杆 + 上一/播放暂停/下一，固定宽 320；**去掉**桌面歌词按钮（菜单栏不提供歌词窗开关）。
//  卡片本体的唯一实现在 `MacMiniPlayerCard`（与 `MacMiniPlayerView` 共用），本文件只是薄壳。
//
//  口径：
//  - 视图层不得直连单例（棘轮 `ViewSharedSingletonContractTests`）：引擎 / 浮窗管理器 /
//    AppServices / Locale 由 `TingFiMacApp` 的 `MenuBarExtra` 场景根注入，本文件只读 `@Environment`。
//  - 「返回主窗」动作在宿主侧：菜单栏面板没有官方 dismiss API，这里先唤起主窗，
//    再把当前 keyWindow（即本面板）关掉 —— **该行为需真机核验**（`MenuBarExtra(.window)`
//    关闭时机由系统控制，代码层面只能尽力而为）。
//

import AppKit
import SwiftUI

struct MacMenuBarNowPlayingView: View {
    @Environment(DesktopWindowsManager.self) private var desktopWindows

    var body: some View {
        MacMiniPlayerCard(placement: .menuBar, onOpenMainWindow: openMainWindow)
    }

    /// 点封面 / 标题返回主窗，并收起菜单栏面板。
    ///
    /// `MenuBarExtra` 没有官方 programmatic dismiss：先记录当前 keyWindow（点击发生时
    /// 通常就是菜单栏面板本身），唤起主窗后再判断 —— 只有它确实不是主窗时才 `close()`，
    /// 避免误关主窗。**此路径需真机核验**（用户 2026-12-09 已知风险项）。
    private func openMainWindow() {
        let panel = NSApp.keyWindow
        desktopWindows.showMainWindow()
        if let panel, panel !== desktopWindows.registeredMainWindow {
            panel.close()
        }
    }
}
