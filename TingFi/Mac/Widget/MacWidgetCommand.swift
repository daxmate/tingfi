//
//  MacWidgetCommand.swift
//  TingFi
//
//  macOS 小组件的跨进程播控命令模型 + 文件队列（唯一实现）。
//
//  为什么不用进程内 handler：小组件扩展与主 App 是两个进程；扩展里拿不到
//  PlayerEngine。widget 的 Button(intent:) 只负责把命令「原子写进 App Group
//  容器的 Commands/ 目录」（一条命令一个 JSON 文件），主 App 侧的
//  MacWidgetCommandBridge 监听目录 → 取出并删除文件（消费即删，天然防重复）→
//  在播放引擎上执行 → reloadTimelines 刷新小组件。
//
//  本文件同时编进 TingFiMac（App 侧读+写）、TingFiMacWidget（扩展侧只写）与
//  TingFiMacTests（纯逻辑单测）——命令模型 / 编解码 / 校验 / 队列只有这一份。
//

import Foundation

// MARK: - 命令模型

/// 小组件能请求的播放动作。rawValue 进 JSON，改名即破坏兼容。
enum MacWidgetCommandAction: String, Codable, Equatable, Sendable {
    case previousTrack
    case togglePlayPause
    case nextTrack
    case playUpNext
}

/// 一条命令：带唯一 id（消费即删 + 去重）、动作、可选队列项标识与时间戳。
struct MacWidgetCommand: Codable, Equatable, Sendable {
    var id: String
    var action: MacWidgetCommandAction
    /// 仅 .playUpNext 使用：upNext 行的稳定标识。
    var upNextStableId: String?
    var createdAt: Date

    /// 超过这个年龄的待消费命令视为陈旧（App 没运行时点了按钮、很久以后才启动）→ 丢弃。
    static let maxAge: TimeInterval = 120

    /// 同进程内入队后的即时唤醒通知（跨进程靠目录事件 + 定时兜底）。
    static let didEnqueueNotification = Notification.Name("TingFiMacWidgetCommandDidEnqueue")

    static func make(
        _ action: MacWidgetCommandAction,
        upNextStableId: String? = nil,
        now: Date = Date(),
        id: String = UUID().uuidString
    ) -> MacWidgetCommand {
        MacWidgetCommand(id: id, action: action, upNextStableId: upNextStableId, createdAt: now)
    }
}

// MARK: - 编解码与校验

/// 命令 JSON 的唯一入口；读侧对损坏数据返回 nil（调用方静默忽略并删文件）。
enum MacWidgetCommandCodec {
    static func encode(_ command: MacWidgetCommand) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(command)
    }

    static func decode(_ data: Data) -> MacWidgetCommand? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MacWidgetCommand.self, from: data)
    }
}

/// fail-closed 校验：任何不合法命令（坏 id / 缺 stableId / 过期）一律不执行。
enum MacWidgetCommandValidation {
    static func isValid(
        _ command: MacWidgetCommand,
        at now: Date = Date(),
        maxAge: TimeInterval = MacWidgetCommand.maxAge
    ) -> Bool {
        guard !command.id.isEmpty else { return false }
        guard now.timeIntervalSince(command.createdAt) <= maxAge else { return false }
        if command.action == .playUpNext {
            guard let stableId = command.upNextStableId,
                  !stableId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        return true
    }
}

// MARK: - 命令文件队列（App Group 容器内）

extension MacWidgetStore {
    /// 命令目录（与快照同目录下的 Commands/；一条命令一个 <id>.json）。
    static let commandDirectoryName = "Commands"

    var commandDirectoryURL: URL {
        directory.appendingPathComponent(Self.commandDirectoryName, isDirectory: true)
    }

    /// 文件名只保留安全字符，避免外部构造的 id 跳出 Commands/ 目录。
    func commandFileURL(forID id: String) -> URL {
        let safe = id.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            .map(String.init)
            .joined()
        let name = safe.isEmpty ? UUID().uuidString : safe
        return commandDirectoryURL.appendingPathComponent("\(name).json")
    }

    /// 扩展侧：原子写入一条命令（先写临时文件再改名，App 不会读到半截 JSON）。
    func enqueueCommand(_ command: MacWidgetCommand) throws {
        let directory = commandDirectoryURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try MacWidgetCommandCodec.encode(command)
        try data.write(to: commandFileURL(forID: command.id), options: .atomic)
    }

    /// 待消费命令文件（App 侧：用于排空循环的结束判断）。
    func pendingCommandFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: commandDirectoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        return urls.filter { $0.pathExtension == "json" }
    }

    /// App 侧：读取并**立即删除**所有命令文件（消费即删 → 每条命令至多执行一次）。
    /// 损坏 / 过期 / 校验失败的命令静默丢弃，只返回按 createdAt、id 升序的合法命令。
    func drainPendingCommands(now: Date = Date()) -> [MacWidgetCommand] {
        let files = pendingCommandFiles()
        var commands: [MacWidgetCommand] = []
        for url in files {
            defer { try? FileManager.default.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url),
                  let command = MacWidgetCommandCodec.decode(data),
                  MacWidgetCommandValidation.isValid(command, at: now) else { continue }
            commands.append(command)
        }
        return commands.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }
}
