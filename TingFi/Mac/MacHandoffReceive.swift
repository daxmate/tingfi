//
//  MacHandoffReceive.swift
//  TingFi
//
//  Handoff 接力播放（T12）· macOS 接收点。
//
//  为什么单开文件：TingFiMacApp.swift 已接近 600 行结构预算；协议回调放扩展里
//  仍然对 AppKit 生效（NSObject 子类 + @objc）。与 iOS SwiftUI 的
//  `.onContinueUserActivity` 是同一 activityType，勿与 Siri 意图混用。
//

import AppKit

extension MacAppDelegate {
    @objc
    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard userActivity.activityType == HandoffPayload.activityType else { return false }
        HandoffCoordinator.shared.handleIncoming(userActivity)
        return true
    }
}
