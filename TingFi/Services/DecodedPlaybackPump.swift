//
//  DecodedPlaybackPump.swift
//  TingFi
//
//  交叉淡化批 4 · B1a 复审修复：把 DecodedSchedulePipeline 落到 AVAudioPlayerNode 上的驱动器。
//
// target: ios-only（只服务 iOS 播放路径）

import AVFoundation
import Foundation

/// 把 `DecodedSchedulePipeline` 的状态机落到排段 sink（`DecodedBufferSinking`）上（仅 iOS 播放路径使用）。
///
/// 全程 `@MainActor`：`.dataPlayedBack` 回调只投递「播完一块」信号，
/// 取块 / 调度都在主线程循环里做，避免在回调线程碰引擎状态。
@MainActor
final class DecodedPlaybackPump {
    private let sink: any DecodedBufferSinking
    private let source: DecodedTrackSource
    private let isPipelineValid: @MainActor () -> Bool
    private let completion: (@Sendable (Bool) -> Void)?
    /// 本次要播的剩余秒数（CUE 虚拟曲目窗口）；nil = 播到源末尾。
    private var remainingSeconds: TimeInterval?

    private var pipeline = DecodedSchedulePipeline()
    /// 已解码、等队列腾位置的下一块。
    private var readyBuffer: AVAudioPCMBuffer?
    private var fetchTask: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pendingSignals = 0
    private var finished = false

    init(
        sink: any DecodedBufferSinking,
        source: DecodedTrackSource,
        playSeconds: TimeInterval? = nil,
        isPipelineValid: @escaping @MainActor () -> Bool,
        completion: (@Sendable (Bool) -> Void)?
    ) {
        self.sink = sink
        self.source = source
        self.remainingSeconds = playSeconds
        self.isPipelineValid = isPipelineValid
        self.completion = completion
    }

    /// 主循环：保持流水线满，直到源结束且队列播完（`true`）或校验失败（`false`）。
    func run() async {
        while !finished {
            guard isPipelineValid() else {
                finish(success: false)
                return
            }
            if pipeline.shouldStartFetch {
                startFetch()
            }
            if pipeline.shouldSchedulePrefetched, let buffer = readyBuffer {
                readyBuffer = nil
                pipeline.commitPrefetch()
                scheduleOnNode(buffer)
            }
            if pipeline.canFinishNaturally {
                finish(success: true)
                return
            }
            await waitForSignal()
        }
    }

    /// seek 失败等外部收尾：保证完成回调只触发一次。
    func abort() {
        finish(success: false)
    }

    // MARK: - 解码预取

    private func startFetch() {
        pipeline.beginFetch()
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // CUE 窗口已播满：不再解码，让流水线自然收尾。
            if let remaining = self.remainingSeconds, remaining <= 0 {
                self.pipeline.finishFetch(hasBuffer: false)
                self.fetchTask = nil
                self.signal()
                return
            }
            do {
                if let decoded = try await self.source.nextBuffer() {
                    let buffer = decoded.buffer
                    if let remaining = self.remainingSeconds {
                        let sampleRate = buffer.format.sampleRate
                        let available = sampleRate > 0 ? Double(buffer.frameLength) / sampleRate : 0
                        if available >= remaining {
                            let frames = AVAudioFrameCount((remaining * sampleRate).rounded())
                            buffer.frameLength = min(frames, buffer.frameLength)
                            self.remainingSeconds = 0
                            if buffer.frameLength == 0 {
                                self.pipeline.finishFetch(hasBuffer: false)
                                self.fetchTask = nil
                                self.signal()
                                return
                            }
                        } else {
                            self.remainingSeconds = remaining - available
                        }
                    }
                    self.readyBuffer = buffer
                    self.pipeline.finishFetch(hasBuffer: true)
                } else {
                    self.pipeline.finishFetch(hasBuffer: false)
                }
            } catch {
                AppLog.error(.general, "❌ Decoded source read failed: \(error.localizedDescription)")
                self.pipeline.failFetch()
            }
            self.fetchTask = nil
            self.signal()
        }
    }

    // MARK: - 播放调度

    private func scheduleOnNode(_ buffer: AVAudioPCMBuffer) {
        sink.scheduleBuffer(
            buffer,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handlePlayedBack()
            }
        }
    }

    private func handlePlayedBack() {
        guard !finished else { return }
        pipeline.didPlayBack()
        signal()
    }

    // MARK: - 信号

    private func signal() {
        if waiters.isEmpty {
            pendingSignals += 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    private func waitForSignal() async {
        if pendingSignals > 0 {
            pendingSignals -= 1
            return
        }
        if finished { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    // MARK: - 收尾

    private func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        pipeline.stop()
        fetchTask?.cancel()
        fetchTask = nil
        readyBuffer = nil
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
        completion?(success)
    }
}
