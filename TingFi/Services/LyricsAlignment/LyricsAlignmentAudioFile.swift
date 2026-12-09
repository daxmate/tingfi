//
//  LyricsAlignmentAudioFile.swift
//  TingFi
//
//  歌词对齐用音频转码：把任意源音频解码成 16 kHz 单声道 Int16 WAV 临时文件。
//  - 为什么落成文件：把 PCM 逐块塞进 SpeechAnalyzer 的 AsyncStream 输入，会在
//    Apple 内部 preRunRecognition 处 EXC_BREAKPOINT（macOS 27.2）或直接挂住
//    （macOS 26.6），必须先落成 WAV 再走 start(inputAudioFile:finishAfterFile:)。
//  - 为什么用 AVAssetReader 而不是 AVAudioFile：AVAudioFile 逐块读真实歌曲会失败——
//    macOS 27.2 抛 NSOSStatusErrorDomain -39 eofErr，macOS 26.6 抛
//    _GenericObjCError.nilError（4 秒短音频能过、4 分钟真实歌曲必挂）。
//    AVAssetReader + AVAssetReaderTrackOutput(16k/1ch/Int16 LPCM) 两端实测稳定。
//  - 为什么不用 reader.timeRange（2026-12-09 取证，675.96s / 44.1k 立体声 FLAC）：
//    默认 AVURLAsset 对 FLAC 的时序是估算值，timeRange 的 seek 会落到错误位置且不报错：
//    请求 237s 实得文件 121.736s 处的音频（444.36s → 190.705s，300s → 143.590s），
//    而解出帧数仍精确等于窗口时长（207.360s）。即「帧数校验」抓不到这种错：
//    内容错 = 中文歌音频配日文歌词，真机 ASR 只命中 1 行。
//    对照：AVURLAssetPreferPreciseDurationAndTimingKey=true 时 seek 正确。
//    → 本实现不再依赖 seek：从文件头顺序解码，丢弃窗口起点之前的 PCM，到终点即停。
//      整轨 675.96s 顺序解码实测 0.55s，代价可接受，且对任何容器/编码都成立。
//  - 临时文件由调用方在结束时 remove()（成功、失败、取消都删）。
//

import AVFoundation
import CoreMedia
import Foundation

/// 临时 16 kHz 单声道 WAV 句柄。
struct LyricsAlignmentAudioFile: Sendable {
    /// SpeechAnalyzer 的稳定分析采样率。
    static let analysisSampleRate: Double = 16_000

    /// 允许的「解出时长比窗口短」容差（秒）。
    ///
    /// 只是帧取整 / CUE 终点比音频末尾多几毫秒的量级；超过即视为文件被截断。
    static let shortfallToleranceSeconds: Double = 0.25

    /// 转换产物（临时文件）。
    let url: URL

    /// 删除临时文件（幂等）。
    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// 把 source 解码成 16 kHz / 单声道 / Int16 WAV，返回临时文件句柄。
    ///
    /// - Parameter audioRange: 只保留这段文件内范围（CUE 分轨）；nil = 整文件。
    ///   产出音频从范围起点重新计时（0 = 范围起点），token 时间因此天然是曲目内相对时间。
    /// - Parameter progress: 0…1，按「已写出时长 / 范围时长」推进。
    /// - Throws: `LyricAlignmentError.audioUnreadable`（临时文件不会残留），
    ///   或 `CancellationError`（调用方取消）。
    static func makeTemporaryWav(
        from source: URL,
        audioRange: LyricAlignmentAudioRange? = nil,
        sampleRate: Double = LyricsAlignmentAudioFile.analysisSampleRate,
        progress: (Double) -> Void = { _ in }
    ) async throws -> LyricsAlignmentAudioFile {
        // 解码用的 AVAssetReader.outputProvider(for:) 是 26.0 起的 API；
        // 低于该版本（本功能整体不可用）按音频不可读处理，不崩。
        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw LyricAlignmentError.audioUnreadable
        }

        let outputURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lyric-align-\(UUID().uuidString).wav")
        // 只有成功返回时才保留文件；任何抛出路径都清掉半成品。
        var completed = false
        defer {
            if !completed {
                try? FileManager.default.removeItem(at: outputURL)
            }
        }

        guard sampleRate > 0,
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: true
              )
        else {
            throw LyricAlignmentError.audioUnreadable
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        // precise 时序：FLAC 的默认时序是估算值（见文件头），打开后 duration 也准。
        // 本实现不 seek，但窗口裁剪与进度仍依赖准确的时长。
        let asset = AVURLAsset(
            url: source,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let track: AVAssetTrack
        do {
            guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
                throw LyricAlignmentError.audioUnreadable
            }
            track = audioTrack
        } catch {
            AppLog.warn(.general, "🎤 Alignment audio open failed: " + error.localizedDescription)
            throw LyricAlignmentError.audioUnreadable
        }

        // AVAudioFile 只在关闭时写 WAV header，所以用 optional 以便提前落盘。
        var writer: AVAudioFile?
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        do {
            reader = try AVAssetReader(asset: asset)
            // 注意：这里不设 reader.timeRange（FLAC seek 不可靠，见文件头）。
            output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            // 新 API（macOS/iOS 26+）用 outputProvider(for:) 取样本，不再 add(_:)。
            writer = try AVAudioFile(
                forWriting: outputURL,
                settings: settings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
        } catch {
            AppLog.warn(.general, "🎤 Alignment reader setup failed: " + error.localizedDescription)
            throw LyricAlignmentError.audioUnreadable
        }
        // ⚠️ outputProvider(for:) 内部才做 addOutput，必须在 start() 之前取到。
        let provider = reader.outputProvider(for: output)
        do {
            try reader.start()
        } catch {
            AppLog.warn(.general, "🎤 Alignment reader start failed: " + error.localizedDescription)
            throw LyricAlignmentError.audioUnreadable
        }

        let assetDuration = (try? await asset.load(.duration)) ?? .zero
        // 窗口时长 = 实际要写的时长；整文件时退化为文件时长。
        let duration = audioRange?.duration ?? assetDuration.seconds
        let startSeconds = max(0, audioRange?.start ?? 0)
        let expectedFrames = AVAudioFramePosition((max(0, duration) * sampleRate).rounded())
        let firstFrame = AVAudioFramePosition((startSeconds * sampleRate).rounded())
        let lastFrame = firstFrame + expectedFrames
        guard expectedFrames > 0 else {
            AppLog.warn(
                .general,
                "🎤 窗口解码无可用时长 start=\(seconds(startSeconds)) "
                    + "end=\(seconds(startSeconds + max(0, duration))) file=\(seconds(assetDuration.seconds))"
            )
            throw LyricAlignmentError.audioUnreadable
        }
        AppLog.info(
            .general,
            "🎤 窗口解码 start=\(seconds(startSeconds)) end=\(seconds(startSeconds + duration)) "
                + "expect=\(seconds(duration))s file=\(seconds(assetDuration.seconds))"
        )

        // 文件时间轴上已从 0 顺序解出的帧数（前缀丢弃靠它定位）。
        var decodedFrames: AVAudioFramePosition = 0
        var writtenFrames: AVAudioFramePosition = 0
        var warnedPTSDrift = false

        while writtenFrames < expectedFrames {
            try Task.checkCancellation()
            guard let ready = try await provider.next() else { break }
            var chunk: AVAudioPCMBuffer?
            var needed = false
            var ptsDrift: Double = 0
            ready.withUnsafeSampleBuffer { sampleBuffer in
                let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
                guard sampleCount > 0 else { return }
                let blockStart = decodedFrames
                let blockEnd = blockStart + AVAudioFramePosition(sampleCount)
                decodedFrames = blockEnd
                // 顺序解码的时间轴自检：PTS 必须跟「已解出帧数」一致（漂移说明解码器跳了）。
                ptsDrift = abs(
                    CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                        - Double(blockStart) / sampleRate
                )
                // 只保留与 [firstFrame, lastFrame) 相交的部分：前缀丢弃、末尾裁掉。
                let copyStart = max(blockStart, firstFrame)
                let copyEnd = min(blockEnd, lastFrame)
                guard copyEnd > copyStart else { return }
                needed = true
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: targetFormat,
                    frameCapacity: AVAudioFrameCount(copyEnd - copyStart)
                ) else {
                    return
                }
                buffer.frameLength = AVAudioFrameCount(copyEnd - copyStart)

                var bufferList = AudioBufferList()
                var blockBuffer: CMBlockBuffer?
                let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                    sampleBuffer,
                    bufferListSizeNeededOut: nil,
                    bufferListOut: &bufferList,
                    bufferListSize: MemoryLayout<AudioBufferList>.size,
                    blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil,
                    flags: 0,
                    blockBufferOut: &blockBuffer
                )
                guard status == noErr else { return }
                let sources = UnsafeMutableAudioBufferListPointer(&bufferList)
                let destinations = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                guard let sourceBuffer = sources.first,
                      let destinationBuffer = destinations.first,
                      let sourceData = sourceBuffer.mData,
                      let destinationData = destinationBuffer.mData else {
                    return
                }
                // Int16 单声道：每帧 2 字节；跳过窗口起点前的部分。
                let offsetBytes = Int(copyStart - blockStart) * MemoryLayout<Int16>.size
                let byteCount = min(
                    max(0, Int(sourceBuffer.mDataByteSize) - offsetBytes),
                    Int(destinationBuffer.mDataByteSize)
                )
                if byteCount > 0 {
                    memcpy(destinationData, sourceData.advanced(by: offsetBytes), byteCount)
                }
                chunk = buffer
            }

            if needed {
                guard let buffer = chunk else {
                    throw LyricAlignmentError.audioUnreadable
                }
                do {
                    try writer?.write(from: buffer)
                } catch {
                    AppLog.warn(.general, "🎤 Alignment WAV write failed: " + error.localizedDescription)
                    throw LyricAlignmentError.audioUnreadable
                }
                writtenFrames += AVAudioFramePosition(buffer.frameLength)
                progress(min(max(Double(writtenFrames) / Double(expectedFrames), 0), 1))
            }
            if !warnedPTSDrift, ptsDrift > 0.5 {
                warnedPTSDrift = true
                AppLog.warn(
                    .general,
                    "🎤 窗口解码时间轴漂移 decoded=\(seconds(Double(decodedFrames) / sampleRate)) "
                        + "drift=\(seconds(ptsDrift))s"
                )
            }
        }

        writer = nil
        if reader.status == .failed {
            AppLog.warn(.general, "🎤 Alignment decode failed: " + String(describing: reader.error))
            throw LyricAlignmentError.audioUnreadable
        }
        // 硬保护：EOF 时样本不足必须显式失败，绝不把短音频当成功交出去。
        if writtenFrames < expectedFrames {
            let shortfall = Double(expectedFrames - writtenFrames) / sampleRate
            if shortfall > Self.shortfallToleranceSeconds {
                AppLog.warn(
                    .general,
                    "🎤 窗口解码不足 decoded=\(seconds(Double(writtenFrames) / sampleRate)) "
                        + "expect=\(seconds(duration))s shortfall=\(seconds(shortfall))s（文件被截断或终点越过文件末尾）"
                )
                throw LyricAlignmentError.audioUnreadable
            }
            AppLog.warn(
                .general,
                "🎤 窗口解码略短 decoded=\(seconds(Double(writtenFrames) / sampleRate)) "
                    + "expect=\(seconds(duration))s shortfall=\(seconds(shortfall))s（容差内）"
            )
        }
        guard writtenFrames > 0 else {
            throw LyricAlignmentError.audioUnreadable
        }
        progress(1)
        let byteCount = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int) ?? 0
        AppLog.info(
            .general,
            "🎤 窗口解码完成 decoded=\(seconds(Double(writtenFrames) / sampleRate)) "
                + "expect=\(seconds(duration))s bytes=\(byteCount)"
        )
        completed = true
        return LyricsAlignmentAudioFile(url: outputURL)
    }

    /// 日志用三位小数秒。
    private static func seconds(_ value: Double) -> String {
        String(format: "%.3f", value)
    }
}
