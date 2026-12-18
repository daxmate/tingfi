//
//  MacWidgetPlaybackIntents.swift
//  TingFi
//
//  macOS 小组件按钮（上一首 / 播放暂停 / 下一首 / 点「接下来」某首直接播）的 AppIntent。
//
//  与 iOS WidgetPlaybackIntents 的区别：iOS 用进程内 handler（AudioPlaybackIntent
//  由系统在主 App 进程后台执行）；macOS 端不依赖「intent 一定在 App 进程执行」，
//  统一改成 App Group 命令文件队列：
//    · perform() 只做一件事 —— 把命令原子写进共享容器 Commands/<id>.json；
//    · 主 App 的 MacWidgetCommandBridge 监听目录 → 取出并删除文件 → 在
//      PlayerEngine 上执行 → reloadTimelines。
//  这样无论 intent 在扩展进程还是主 App 进程执行，行为一致；App 未运行时命令
//  留在磁盘上等下次启动消费（超过 maxAge 的陈旧命令丢弃）。
//
//  本文件同时编进 TingFiMac 与 TingFiMacWidget（两端都必须能解析 intent 类型）。
//

import AppIntents
import Foundation

// MARK: - 入队入口

/// 扩展/主 App 两端共用的命令提交点：写文件 + 同进程通知。
@MainActor
enum MacWidgetIntentRunner {
    static func submit(_ command: MacWidgetCommand) {
        guard let store = MacWidgetStore.resolve() else { return }
        do {
            try store.enqueueCommand(command)
        } catch {
            return // fail-closed：写不进共享容器就放弃本次点击，不崩。
        }
        NotificationCenter.default.post(name: MacWidgetCommand.didEnqueueNotification, object: nil)
    }
}

// MARK: - 三个播控按钮

struct MacWidgetPreviousTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let identifier = "com.daxmate.tingfi.macwidget.previousTrack"

    @MainActor
    func perform() async throws -> some IntentResult {
        MacWidgetIntentRunner.submit(.make(.previousTrack))
        return .result()
    }
}

struct MacWidgetPlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let identifier = "com.daxmate.tingfi.macwidget.togglePlayPause"

    @MainActor
    func perform() async throws -> some IntentResult {
        MacWidgetIntentRunner.submit(.make(.togglePlayPause))
        return .result()
    }
}

struct MacWidgetNextTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let identifier = "com.daxmate.tingfi.macwidget.nextTrack"

    @MainActor
    func perform() async throws -> some IntentResult {
        MacWidgetIntentRunner.submit(.make(.nextTrack))
        return .result()
    }
}

// MARK: - 「接下来」点行直接播

struct MacWidgetPlayUpNextIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Next Item"
    static let identifier = "com.daxmate.tingfi.macwidget.playUpNext"

    @Parameter(title: "Track")
    var stableId: String

    init(stableId: String) {
        self.stableId = stableId
    }

    init() {
        self.stableId = ""
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = stableId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        MacWidgetIntentRunner.submit(.make(.playUpNext, upNextStableId: trimmed))
        return .result()
    }
}

// MARK: - macOS 27 执行位置

// macOS 27 起系统按 allowedExecutionTargets 决定执行进程：显式固定为主 App 进程
// （与 AudioPlaybackIntent 的既有语义一致；App 未运行由系统后台拉起）。
@available(macOS 27.0, *)
extension MacWidgetPreviousTrackIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}

@available(macOS 27.0, *)
extension MacWidgetPlayPauseIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}

@available(macOS 27.0, *)
extension MacWidgetNextTrackIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}

@available(macOS 27.0, *)
extension MacWidgetPlayUpNextIntent {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
}
