//
//  MacWidgetCommandBridge.swift
//  TingFi
//  TingFiMac target only.
//
//  App 侧的小组件命令消费者（唯一实现）：监听 App Group 容器的 Commands/ 目录，
//  排空命令文件（消费即删）→ 在 PlayerEngine 上执行 → reloadTimelines 刷新小组件。
//
//  触发路径：① 同进程 intent 入队后的本地通知（macOS 27+ allowedExecutionTargets=.main）；
//  ② 扩展进程写入触发的目录 vnode 事件；③ 1.5s 兜底轮询（事件丢失 / App 启动积压）。
//

import Foundation
import WidgetKit

@MainActor
final class MacWidgetCommandBridge {
    static let shared = MacWidgetCommandBridge()

    private var started = false
    private var directorySource: DispatchSourceFileSystemObject?
    private var pollTimer: Timer?
    private var notificationObserver: NSObjectProtocol?
    private var isDraining = false

    private init() {}

    /// App 启动时装一次（幂等）：先消费启动前积压的命令，再挂目录监听 + 兜底轮询。
    func start() {
        guard !started else { return }
        started = true

        notificationObserver = NotificationCenter.default.addObserver(
            forName: MacWidgetCommand.didEnqueueNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.drain() }
        }

        installDirectoryWatch()

        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.drain() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        drain()
    }

    // MARK: - 监听

    private func installDirectoryWatch() {
        guard let store = MacWidgetStore.resolve() else { return }
        let directory = store.commandDirectoryURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .extend, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in self?.drain() }
        }
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
        directorySource = source
    }

    // MARK: - 消费

    private func drain() {
        guard !isDraining, let store = MacWidgetStore.resolve() else { return }
        let commands = store.drainPendingCommands()
        guard !commands.isEmpty else { return }
        isDraining = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            for command in commands {
                await self.execute(command)
            }
            // 命令执行后立即让小组件重算（引擎写侧 publish 也会在本轮结束时刷新一次）。
            try? await Task.sleep(for: .milliseconds(200))
            WidgetCenter.shared.reloadTimelines(ofKind: MacWidgetKind.player)
            self.isDraining = false
            self.drain()
        }
    }

    private func execute(_ command: MacWidgetCommand) async {
        let engine = PlayerEngine.shared
        // 没有正在播放的曲目（空态）：命令无意义，静默忽略。
        guard engine.currentTrack != nil else { return }
        switch command.action {
        case .previousTrack:
            AppLog.info(.general, "🖥️ MacWidget 命令: previousTrack")
            await engine.previousTrack()
        case .togglePlayPause:
            AppLog.info(.general, "🖥️ MacWidget 命令: togglePlayPause")
            engine.togglePlayPause()
        case .nextTrack:
            AppLog.info(.general, "🖥️ MacWidget 命令: nextTrack")
            await engine.nextTrack()
        case .playUpNext:
            guard let stableId = command.upNextStableId, !stableId.isEmpty else { return }
            guard let index = engine.playbackQueue.firstIndex(where: { $0.stableId == stableId }) else {
                AppLog.warn(.general, "⚠️ MacWidget playUpNext 忽略：队列里找不到 \(stableId)")
                return
            }
            AppLog.info(.general, "🖥️ MacWidget 命令: playUpNext \(stableId) @\(index)")
            await engine.jumpToQueueIndex(index)
        }
        // macOS 的 play()/pause() 不直接调 updateWidgetData：命令执行后这里统一补一次。
        engine.updateWidgetData()
    }
}
