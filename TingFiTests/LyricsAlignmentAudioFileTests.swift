//
//  LyricsAlignmentAudioFileTests.swift
//  TingFiTests
//
//  歌词对齐：源音频 → 16k 单声道 Int16 WAV 的转码契约。
//

import AVFoundation
import Foundation
import Testing

@testable import TingFi
@Suite(.serialized)
struct LyricsAlignmentAudioFileTests {
    private static let tempPrefix = "lyric-align-"

    // MARK: - 夹具

    /// 程序化生成 2 秒 44.1k 立体声正弦 WAV（与转码目标格式完全不同，保证真的走转换）。
    private func makeSineSource(
        seconds: Double = 2,
        sampleRate: Double = 44_100,
        channels: AVAudioChannelCount = 2
    ) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(Self.tempPrefix + "source-\(UUID().uuidString).wav")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(seconds * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            Issue.record("无法创建源音频 buffer")
            return url
        }
        buffer.frameLength = frameCount
        let isFloat = format.commonFormat == .pcmFormatFloat32
        for channel in 0 ..< Int(format.channelCount) {
            let sampleCount = Int(frameCount)
            for index in 0 ..< sampleCount {
                let value = sin(2 * Double.pi * 440 * Double(index) / sampleRate) * 0.5
                if isFloat {
                    buffer.floatChannelData?[channel][index] = Float(value)
                } else {
                    buffer.int16ChannelData?[channel][index] = Int16(value * Double(Int16.max))
                }
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// 当前 NSTemporaryDirectory 里本特性留下的文件（用于「不留残留」断言）。
    private func temporaryArtifacts() -> Set<String> {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(entries.filter { $0.hasPrefix(Self.tempPrefix) })
    }

    /// 程序化生成「分段纯音」WAV：第 i 段频率 = frequencies[i]，每段 secondsPerTone 秒。
    ///
    /// 用途：证明「窗口起点被跳过、窗口终点被裁掉」——每段频率不同，回读后数过零即可定位。
    private func makeToneSource(
        frequencies: [Double],
        secondsPerTone: Double = 2,
        sampleRate: Double = 44_100,
        channels: AVAudioChannelCount = 1
    ) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(Self.tempPrefix + "tones-\(UUID().uuidString).wav")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        let format = file.processingFormat
        let framesPerTone = Int(secondsPerTone * sampleRate)
        let totalFrames = AVAudioFrameCount(framesPerTone * frequencies.count)
        guard totalFrames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            Issue.record("无法创建分段纯音 buffer")
            return url
        }
        buffer.frameLength = totalFrames
        let isFloat = format.commonFormat == .pcmFormatFloat32
        for index in 0 ..< Int(totalFrames) {
            let tone = min(index / max(framesPerTone, 1), frequencies.count - 1)
            let value = sin(2 * Double.pi * frequencies[tone] * Double(index) / sampleRate) * 0.5
            for channel in 0 ..< Int(format.channelCount) {
                if isFloat {
                    buffer.floatChannelData?[channel][index] = Float(value)
                } else {
                    buffer.int16ChannelData?[channel][index] = Int16(value * Double(Int16.max))
                }
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// 回读转码产物，返回解交织 Float32 采样与采样率。
    private func readMonoSamples(_ url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount)
        else {
            return ([], file.processingFormat.sampleRate)
        }
        try file.read(into: buffer)
        guard let samples = buffer.floatChannelData?[0] else {
            return ([], file.processingFormat.sampleRate)
        }
        return (
            Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))),
            file.processingFormat.sampleRate
        )
    }

    /// 过零率估基频（纯正弦足够准）：每秒过零次数 ÷ 2。
    private func dominantFrequency(_ samples: [Float], sampleRate: Double) -> Double {
        guard samples.count > 2, sampleRate > 0 else { return 0 }
        var crossings = 0
        for index in 1 ..< samples.count where (samples[index - 1] < 0) != (samples[index] < 0) {
            crossings += 1
        }
        return Double(crossings) / 2 / (Double(samples.count) / sampleRate)
    }

    // MARK: - 用例

    @Test("44.1k 立体声 → 16k 单声道 Int16，帧数与可解码性正确")
    func convertsToSixteenKiloMono() async throws {
        let source = try makeSineSource()
        defer { try? FileManager.default.removeItem(at: source) }

        var fractions: [Double] = []
        let converted = try await LyricsAlignmentAudioFile.makeTemporaryWav(from: source) { fractions.append($0) }
        defer { converted.remove() }

        #expect(FileManager.default.fileExists(atPath: converted.url.path))
        #expect(converted.url.pathExtension == "wav")

        let output = try AVAudioFile(forReading: converted.url)
        // 落盘格式看 fileFormat（processingFormat 恒为 Float32 解交织，不能代表磁盘格式）。
        let onDisk = output.fileFormat
        #expect(onDisk.sampleRate == 16_000)
        #expect(onDisk.channelCount == 1)
        #expect(onDisk.commonFormat == .pcmFormatInt16)
        #expect(onDisk.isInterleaved)
        #expect(abs(Double(output.length) - 32_000) < 200, "2 秒 16k 应约 32000 帧，实际 \(output.length)")

        // 读得回来 = 文件结构（header + 数据块）完好。
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 4_096) else {
            Issue.record("无法创建回读 buffer")
            return
        }
        try output.read(into: buffer, frameCount: 4_096)
        #expect(buffer.frameLength == 4_096)

        #expect(fractions.isEmpty == false)
        #expect(fractions.last == 1)
        #expect(fractions == fractions.sorted(), "进度必须单调不回退")
    }

    @Test("显式 remove 后临时文件消失，且可重复调用")
    func removeDeletesFile() async throws {
        let source = try makeSineSource(seconds: 0.5)
        defer { try? FileManager.default.removeItem(at: source) }

        let converted = try await LyricsAlignmentAudioFile.makeTemporaryWav(from: source)
        #expect(FileManager.default.fileExists(atPath: converted.url.path))

        converted.remove()
        #expect(!FileManager.default.fileExists(atPath: converted.url.path))

        converted.remove()
        #expect(!FileManager.default.fileExists(atPath: converted.url.path))
    }

    @Test("源文件不存在 → 抛 audioUnreadable 且不留临时文件")
    func missingSourceLeavesNoArtifact() async throws {
        let before = temporaryArtifacts()
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(Self.tempPrefix + "missing-\(UUID().uuidString).mp3")

        await #expect(throws: LyricAlignmentError.self) {
            _ = try await LyricsAlignmentAudioFile.makeTemporaryWav(from: missing)
        }

        let leaked = temporaryArtifacts().subtracting(before)
        #expect(leaked.isEmpty, "不应残留临时文件：\(leaked)")
    }

    @Test("窗口起点不为 0：只解窗口那段（丢弃文件开头，频率对得上）")
    func windowStartsWithNonZeroOffset() async throws {
        // 6 秒：0–2s 300Hz（文件开头）、2–4s 900Hz（本窗）、4–6s 1500Hz（窗口之后）。
        let source = try makeToneSource(frequencies: [300, 900, 1500])
        defer { try? FileManager.default.removeItem(at: source) }

        let converted = try await LyricsAlignmentAudioFile.makeTemporaryWav(
            from: source,
            audioRange: LyricAlignmentAudioRange(start: 2, end: 4)
        )
        defer { converted.remove() }

        let (samples, rate) = try readMonoSamples(converted.url)
        #expect(rate == 16_000)
        #expect(abs(Double(samples.count) / rate - 2.0) < 0.05, "窗口 2s 应约 32000 帧，实际 \(samples.count)")

        // 真机 2026-12-09：timeRange seek 落到错误位置时，这里会读到文件开头（300Hz）。
        let frequency = dominantFrequency(samples, sampleRate: rate)
        #expect(abs(frequency - 900) < 60, "窗口内应是 900Hz，实际 \(frequency)Hz（起点未被跳过？）")
    }

    @Test("窗口时长校验：写出帧数 = 窗口时长 × 16k（末尾超出部分裁掉）")
    func windowTrimsToRequestedDuration() async throws {
        let source = try makeToneSource(frequencies: [300, 900, 1500])
        defer { try? FileManager.default.removeItem(at: source) }

        // 2.6–5.1 既不贴块边界、也不贴音段边界：必须按采样点精确裁剪。
        let converted = try await LyricsAlignmentAudioFile.makeTemporaryWav(
            from: source,
            audioRange: LyricAlignmentAudioRange(start: 2.6, end: 5.1)
        )
        defer { converted.remove() }

        let (samples, rate) = try readMonoSamples(converted.url)
        #expect(rate == 16_000)
        #expect(
            abs(Double(samples.count) - 2.5 * rate) <= 16,
            "2.5s 窗口应约 40000 帧（±1ms），实际 \(samples.count)"
        )
    }

    @Test("窗口越过文件末尾：解码不足即抛 audioUnreadable，不留临时文件")
    func windowBeyondFileEndThrows() async throws {
        let source = try makeToneSource(frequencies: [300, 900, 1500]) // 共 6 秒
        defer { try? FileManager.default.removeItem(at: source) }
        // 快照必须在源文件落盘之后：源文件同样带 lyric-align- 前缀。
        let before = temporaryArtifacts()

        await #expect(throws: LyricAlignmentError.self) {
            _ = try await LyricsAlignmentAudioFile.makeTemporaryWav(
                from: source,
                audioRange: LyricAlignmentAudioRange(start: 4, end: 10)
            )
        }

        let leaked = temporaryArtifacts().subtracting(before)
        #expect(leaked.isEmpty, "不应残留临时文件：\(leaked)")
    }
}
