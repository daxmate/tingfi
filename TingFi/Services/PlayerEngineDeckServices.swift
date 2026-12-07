//
//  PlayerEngineDeckServices.swift
//  TingFi
//
//  Q7 第二阶段 B2：交叉淡化 / gapless 排段的副作用出口契约（唯一注入入口的加法面）。
//
//  为什么单独成文件：+Crossfade 已接近结构预算的 600 行上限；把「deck / 定时器 /
//  时间源」三类出口与生产 conformance 拆出后，淡化逻辑本身保持原样、单文件仍在预算内。
//
//  设计口径与 play() 传输层一致：
//    - 生产实现 = 逐字转调引擎原有节点方法（见文件末尾 conformance）；
//    - 测试经 PlayerEngine(dependencies:) 注入替身，可在无音频设备的模拟器里
//      执行淡化状态机、排段与曲终判定的每条分支；
//    - seam 为 nil 时（生产实例）落回引擎自身 / 系统定时器 / Date()。
//
import AVFoundation
import Foundation

// MARK: - 注入出口（Q7 第二阶段 B2）

/// 双 deck 音频出口：节点起停 / 排段 / 增益 / node 时间。
///
/// 收口原因同 play() 传输层：交叉淡化与 gapless 排段直接操作 AVAudioPlayerNode，
/// CI 模拟器没有音频设备也造不出已挂载节点 —— 把「节点操作」抽成协议后，测试
/// 注入替身即可真实执行状态机与分支判定。
@MainActor
protocol PlaybackDeckControlling: AnyObject {
    /// 引擎是否在运行（只读，不启动）。
    var isAudioEngineRunning: Bool { get }
    /// 当前出声 deck 的节点是否在播放。
    var isActiveDeckPlaying: Bool { get }
    /// 停掉并复位指定 deck。
    func stopAndResetDeck(_ deck: CrossfadeDeck)
    /// 播放指定 deck 的节点。
    func playDeck(_ deck: CrossfadeDeck)
    /// 在指定 deck 排一段（完成时机 = `.dataPlayedBack`）。
    func scheduleDeckSegment(
        _ deck: CrossfadeDeck,
        file: AVAudioFile,
        startingFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        completion: @escaping @Sendable () -> Void
    )
    /// 指定 deck 的淡化增益（dB）。
    func setDeckGain(_ deck: CrossfadeDeck, decibels: Float)
    /// 指定 deck 已播放秒数（未挂载 / 未运行 = 0）。
    func deckElapsedSeconds(_ deck: CrossfadeDeck, sampleRate: Double) -> Double
    /// 当前出声 deck 的采样时间（未挂载 / 未运行 = nil）。
    func activeDeckSampleTime() -> AVAudioFramePosition?
}

/// 定时器工厂（淡化监控 / 包络 tick / 后台曲终检查）。
@MainActor
protocol PlaybackTimerScheduling {
    func scheduleRepeating(interval: TimeInterval, fire: @escaping @Sendable @MainActor () -> Void) -> Timer
}

/// 真实时间源（淡化进度）。
@MainActor
protocol PlaybackClockProviding {
    var now: Date { get }
}

/// 生产定时器：系统 `Timer`（与原实现同一构造方式）。
@MainActor
struct SystemPlaybackTimers: PlaybackTimerScheduling {
    static let shared = SystemPlaybackTimers()

    func scheduleRepeating(interval: TimeInterval, fire: @escaping @Sendable @MainActor () -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            Task { @MainActor in fire() }
        }
    }
}

/// 生产时间源：`Date()`（与原实现逐字一致）。
@MainActor
struct SystemPlaybackClock: PlaybackClockProviding {
    static let shared = SystemPlaybackClock()
    var now: Date { Date() }
}

// MARK: - 注入出口解析（Q7-2 B2）

extension PlayerEngine {
    /// 交叉淡化 / 排段实际使用的 deck 出口：注入优先，否则引擎自身。
    var deckDependencies: any PlaybackDeckControlling { crossfadeDeckSeam ?? self }

    /// 定时器工厂：注入优先，否则系统定时器（构造方式与注入前一致）。
    var timerDependencies: any PlaybackTimerScheduling { playbackTimerSeam ?? SystemPlaybackTimers.shared }

    /// 时间源：注入优先，否则 `Date()`。
    var clockDependencies: any PlaybackClockProviding { playbackClockSeam ?? SystemPlaybackClock.shared }
}

// MARK: - 生产依赖实现（Q7-2 B2）

// 注入前这些 deck 操作本来就写在淡化/排段代码里；这里只做协议转调，
// 生产路径的节点/增益/时间读取与注入前逐字一致。
extension PlayerEngine: PlaybackDeckControlling {
    var isAudioEngineRunning: Bool { audioEngine.isRunning }

    var isActiveDeckPlaying: Bool { crossfadeActivePlayerNode.isPlaying }

    func stopAndResetDeck(_ deck: CrossfadeDeck) {
        let node = crossfadePlayerNode(for: deck)
        node.stop()
        node.reset()
    }

    func playDeck(_ deck: CrossfadeDeck) {
        crossfadePlayerNode(for: deck).play()
    }

    func scheduleDeckSegment(
        _ deck: CrossfadeDeck,
        file: AVAudioFile,
        startingFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        completion: @escaping @Sendable () -> Void
    ) {
        crossfadePlayerNode(for: deck).scheduleSegment(
            file,
            startingFrame: startingFrame,
            frameCount: frameCount,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { _ in completion() }
    }

    func setDeckGain(_ deck: CrossfadeDeck, decibels: Float) {
        crossfadeGainNode(for: deck).globalGain = decibels
    }

    func deckElapsedSeconds(_ deck: CrossfadeDeck, sampleRate: Double) -> Double {
        elapsedOfPlayerNode(crossfadePlayerNode(for: deck), sampleRate: sampleRate)
    }

    func activeDeckSampleTime() -> AVAudioFramePosition? {
        currentNodeSampleTime()
    }
}
