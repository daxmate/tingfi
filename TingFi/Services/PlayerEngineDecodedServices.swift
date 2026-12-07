//
//  PlayerEngineDecodedServices.swift
//  TingFi
//
//  Q7-2 B6a：解码播放路径（+DecodedPlayback / +DecodedScheduling / DecodedPlaybackPump）的
//  副作用出口契约。
//
//  为什么：解码路由直接构造 SFBTrack / 解码器 / DecodedTrackSource，并把已解码块排到
//  AVAudioPlayerNode。CI 模拟器没有音频设备，也造不出已挂载的 playerNode（未挂载节点调
//  scheduleBuffer 会抛 ObjC 异常，直接崩测试）。把这两处收进协议后，测试注入替身即可
//  真实执行载入 / 起播 / seek / 曲终 / 排段流水线的每个分支。
//
//  口径与 B2–B5 一致：生产实现逐字转调原调用，seam 为 nil 落回系统实现 / 引擎自身节点，
//  调用点其余逻辑零变化。
//
// target: ios-only（探测与装配只在 iOS 播放路径使用；sink 契约保持两端可编译，
//  因为 DecodedPlaybackPump 在 macOS target 也会被编译）
import AVFoundation
import Foundation
import SFBAudioEngine

// MARK: - 节点排段出口

/// `AVAudioPlayerNode.scheduleBuffer` 的最小等价面（只含解码流水线真正用到的那一次调用）。
///
/// 为什么协议化：未挂载 / 未建图节点上调用 `scheduleBuffer` 会抛 ObjC 异常（测试进程直接崩），
/// 收进协议后 pump 可以用替身驱动 `.dataPlayedBack` 回调链。
///
/// 完成回调标 `@Sendable`：`AVAudioPlayerNode.scheduleBuffer` 的回调可能在其队列线程执行，
/// SDK 已把该参数声明为 `@Sendable`；seam 与生产实现保持同一契约才能逐字转调
/// （否则 Swift 6 严格并发会在转调处报「non-Sendable 参数传给 @Sendable 闭包」）。
@MainActor
protocol DecodedBufferSinking: AnyObject {
    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completionCallbackType: AVAudioPlayerNodeCompletionCallbackType,
        completionHandler: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void
    )
}

/// 生产实现：逐字转调 `AVAudioPlayerNode`（`at: nil`、`options: []` 与注入前一致）。
extension AVAudioPlayerNode: DecodedBufferSinking {
    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completionCallbackType: AVAudioPlayerNodeCompletionCallbackType,
        completionHandler: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void
    ) {
        scheduleBuffer(
            buffer,
            at: nil,
            options: [],
            completionCallbackType: completionCallbackType,
            completionHandler: completionHandler
        )
    }
}

#if os(iOS)
    // MARK: - 解码源探测

    /// 一次解码源探测的客观事实：生产由 SFBTrack + 解码器给出，测试由替身直接给。
    struct DecodedSourceProbe {
        /// 已装配的解码源（生产在探测内部用同一次取到的解码器构造）。
        var source: DecodedTrackSource
        /// 引擎目标格式（标准 Float32，采样率 / 声道沿用解码器输出）。
        var format: AVAudioFormat
        /// 生产：`decoder.open()` 的错误（不阻断，调用方只记警告）；测试恒 nil。
        var openError: (any Error)?
    }

    /// 探测失败的类型化原因（日志文案由调用点照原样记录，契约层不写日志）。
    enum DecodedSourceProbeError: Error {
        /// 该格式没有可用解码器。
        case noAvailableDecoder
        /// 解码器输出格式非法（描述用于既有日志文案）。
        case invalidProcessingFormat(String)
    }

    /// 解码源创建：SFBTrack / 解码器选择与 open / 目标格式 / 源装配 / 时长读取。
    @MainActor
    protocol DecodedSourceProbing {
        /// 探测并装配解码源；失败抛 `DecodedSourceProbeError`。
        func probe(url: URL, enableDoP: Bool) async throws -> DecodedSourceProbe
        /// 解码源总时长（秒；未知为 0）。
        func durationSeconds(of source: DecodedTrackSource) async -> TimeInterval
    }

    /// 生产探测：SFBTrack（后台读元数据）+ 解码器创建 + open + 目标格式。
    struct SystemDecodedSourceProber: DecodedSourceProbing {
        static let shared = SystemDecodedSourceProber()

        func probe(url: URL, enableDoP: Bool) async throws -> DecodedSourceProbe {
            // SFBTrack 的 init 同步读整首歌元数据（TagLib），放后台避免主线程卡顿。
            let sfbtrack = await Task.detached(priority: .userInitiated) { SFBTrack(url: url) }.value
            try Task.checkCancellation()

            guard let decoder = try sfbtrack.decoder(enableDoP: enableDoP) else {
                throw DecodedSourceProbeError.noAvailableDecoder
            }
            var openError: (any Error)?
            do {
                try decoder.open()
            } catch {
                // 与 SFBAudioEngineManager 的处理一致：个别解码器不显式 open 也能读，
                // 真正的读失败由 DecodedTrackSource 上抛并触发可见降级。
                openError = error
            }

            let processingFormat = decoder.processingFormat
            guard processingFormat.sampleRate > 0,
                  processingFormat.channelCount > 0,
                  let targetFormat = AVAudioFormat(
                      standardFormatWithSampleRate: processingFormat.sampleRate,
                      channels: processingFormat.channelCount
                  ) else {
                throw DecodedSourceProbeError.invalidProcessingFormat("\(processingFormat)")
            }
            let source = try DecodedTrackSource(decoder: decoder, targetFormat: targetFormat)
            return DecodedSourceProbe(source: source, format: targetFormat, openError: openError)
        }

        func durationSeconds(of source: DecodedTrackSource) async -> TimeInterval {
            await source.durationSeconds
        }
    }

    // MARK: - 注入出口（Q7-2 B6a）

    /// 解码播放路径的注入集合。只由测试写入；生产实例恒 nil。
    struct DecodedPlaybackSeams {
        /// 解码源探测；nil = 生产 `SystemDecodedSourceProber`。
        var prober: (any DecodedSourceProbing)?
        /// 排段 sink 工厂；nil = 生产引擎当前 deck 的 `AVAudioPlayerNode`。
        var bufferSink: (@MainActor () -> any DecodedBufferSinking)?
    }

    extension PlayerEngine {
        /// 解码源探测：注入优先，否则生产 SFBTrack + 解码器。
        var decodedSourceProber: any DecodedSourceProbing {
            decodedPlaybackSeams?.prober ?? SystemDecodedSourceProber.shared
        }

        /// 排段 sink：注入优先，否则当前出声 deck 的播放节点。
        var decodedBufferSink: any DecodedBufferSinking {
            if let makeSink = decodedPlaybackSeams?.bufferSink { return makeSink() }
            return crossfadeActivePlayerNode
        }
    }
#endif
