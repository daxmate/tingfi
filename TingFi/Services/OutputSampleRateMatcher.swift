//
//  OutputSampleRateMatcher.swift
//  TingFi
//
//  切歌时把**输出设备标称采样率**对齐到曲目采样率（macOS 专属，2026-12-09 采样率匹配批）。
//
//  设计要点（任务包 §需求）：
//  · 默认开，设置页可关；关掉 = 完全不动设备（已切过的会恢复）。
//  · 保护：先查设备支持列表，不支持不切并记一行日志；与当前值相同跳过。
//  · 切换前 30ms 淡出、切完淡入 —— 复用 App 音量（mainMixerNode.outputVolume），
//    不另造一套淡化；切完写回用户音量（PlayerEngine.volume）。
//  · 停止播放超过 30 秒 / App 退出时恢复进入前的采样率（记住原值）。
//  · 失败一律降级：任何 CoreAudio 错误只记日志，不影响播放。
//
//  设备 IO 在 OutputDeviceSampleRate；判定在 OutputSampleRatePolicy（纯函数，有单测）。
//

#if os(macOS)
    import AppKit
    import AVFoundation
    import Foundation

    @MainActor
    final class OutputSampleRateMatcher {
        static let shared = OutputSampleRateMatcher()

        /// 切换淡出/淡入时长（秒，任务包口径 30ms）。
        static let fadeSeconds: Double = 0.03
        /// 停止播放多久后恢复设备原采样率（秒）。
        static let idleRestoreSeconds: Double = 30
        /// 恢复判定轮询间隔（秒）。
        private static let restorePollSeconds: UInt64 = 1

        /// 进入本功能前设备的原值（只在**成功切换**后写入；恢复后清空）。
        private var originalState: (deviceID: AudioDeviceID, rate: Double)?
        private var restoreTask: Task<Void, Never>?
        private var terminateObserver: NSObjectProtocol?
        private var isSwitching = false

        private init() {}

        // MARK: - 切歌入口

        /// 切歌时调用（在停止旧曲之前，这样淡出作用在还在响的旧曲上）。
        func prepareForTrack(sampleRate: Double?) async {
            registerTerminationObserverIfNeeded()

            guard DeleteSettings.load().sampleRateMatchingEnabled else {
                if originalState != nil {
                    await restoreDevice(reason: "设置已关闭")
                }
                return
            }

            // 设备 IO 离主线程（HAL 调用可能阻塞数毫秒）
            guard let snapshot = await Task.detached(priority: .userInitiated, operation: {
                OutputDeviceSampleRate.snapshot()
            }).value else {
                AppLog.info(.general, "🎚️ 采样率匹配跳过：拿不到输出设备")
                return
            }

            let decision = OutputSampleRatePolicy.decide(
                trackRate: sampleRate,
                deviceRate: snapshot.currentRate,
                supportedRates: snapshot.supportedRates,
                enabled: true
            )

            switch decision {
            case let .none(reason):
                AppLog.info(.general, "🎚️ 采样率匹配跳过：\(reason.logText)（曲目 \(Self.describe(sampleRate))，设备 \(Int(snapshot.currentRate))Hz）")
            case let .switchTo(rate):
                await applySwitch(to: rate, from: snapshot)
            }
        }

        // MARK: - 切换

        private func applySwitch(to rate: Double, from snapshot: OutputSampleRateSnapshot) async {
            guard !isSwitching else { return }
            isSwitching = true
            defer { isSwitching = false }

            AppLog.info(.general, "🎚️ 采样率匹配：设备 \(Int(snapshot.currentRate))Hz → \(Int(rate))Hz")

            await rampMixerVolume(to: 0, seconds: Self.fadeSeconds)

            let status = await Task.detached(priority: .userInitiated, operation: {
                OutputDeviceSampleRate.setNominalSampleRate(rate, deviceID: snapshot.deviceID)
            }).value

            // 无论成功与否都把音量淡回去：失败也必须保证还在响
            await rampMixerVolume(to: Float(PlayerEngine.shared.volume), seconds: Self.fadeSeconds)

            guard status == noErr else {
                AppLog.warn(.general, "⚠️ 采样率匹配失败（已降级，播放不受影响）：OSStatus \(status)")
                return
            }

            if originalState == nil {
                originalState = (snapshot.deviceID, snapshot.currentRate)
            }
            startIdleRestoreMonitor()
        }

        // MARK: - 恢复

        /// 停止播放超过 30 秒 → 恢复进入本功能前的设备采样率。
        private func startIdleRestoreMonitor() {
            restoreTask?.cancel()
            restoreTask = Task { [weak self] in
                var idleSeconds = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: Self.restorePollSeconds * 1_000_000_000)
                    guard let self else { return }
                    guard originalState != nil else { return }

                    if PlayerEngine.shared.isPlaying {
                        idleSeconds = 0
                        continue
                    }
                    if !DeleteSettings.load().sampleRateMatchingEnabled {
                        await restoreDevice(reason: "设置已关闭")
                        return
                    }
                    idleSeconds += Int(Self.restorePollSeconds)
                    if idleSeconds >= Int(Self.idleRestoreSeconds) {
                        await restoreDevice(reason: "停止播放超过 \(Int(Self.idleRestoreSeconds)) 秒")
                        return
                    }
                }
            }
        }

        /// 恢复设备原采样率（异步路径；恢复后停掉监视任务）。
        private func restoreDevice(reason: String) async {
            restoreTask?.cancel()
            restoreTask = nil
            guard let original = originalState else { return }
            originalState = nil

            let status = await Task.detached(priority: .utility, operation: {
                OutputDeviceSampleRate.setNominalSampleRate(original.rate, deviceID: original.deviceID)
            }).value
            if status == noErr {
                AppLog.info(.general, "🎚️ 采样率已恢复为 \(Int(original.rate))Hz（\(reason)）")
            } else {
                AppLog.warn(.general, "⚠️ 采样率恢复失败（已降级）：OSStatus \(status)")
            }
        }

        /// App 退出：异步任务不会再跑，同步尽力恢复（退出路径允许短暂阻塞）。
        private func restoreSynchronouslyOnTerminate() {
            restoreTask?.cancel()
            restoreTask = nil
            guard let original = originalState else { return }
            originalState = nil
            let status = OutputDeviceSampleRate.setNominalSampleRate(original.rate, deviceID: original.deviceID)
            if status == noErr {
                AppLog.info(.general, "🎚️ App 退出：采样率已恢复为 \(Int(original.rate))Hz")
            } else {
                AppLog.warn(.general, "⚠️ App 退出时采样率恢复失败：OSStatus \(status)")
            }
        }

        private func registerTerminationObserverIfNeeded() {
            guard terminateObserver == nil else { return }
            terminateObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    OutputSampleRateMatcher.shared.restoreSynchronouslyOnTerminate()
                }
            }
        }

        // MARK: - 淡化（复用 App 音量，不另造一套）

        /// 把 mainMixerNode 音量线性推到目标值。未在播放时直接写入（无音频可淡）。
        private func rampMixerVolume(to target: Float, seconds: Double) async {
            let engine = PlayerEngine.shared
            let mixer = engine.audioEngine.mainMixerNode
            guard engine.isPlaying, engine.audioEngine.isRunning else {
                mixer.outputVolume = target
                return
            }

            let start = mixer.outputVolume
            let steps = 3
            for step in 1 ... steps {
                mixer.outputVolume = start + (target - start) * Float(Double(step) / Double(steps))
                if step < steps {
                    let interval = seconds / Double(steps)
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                }
            }
        }

        // MARK: - 日志辅助

        private static func describe(_ rate: Double?) -> String {
            guard let rate, rate > 0 else { return "未知" }
            return "\(Int(rate))Hz"
        }
    }
#endif
