//
//  SFBEngineServices.swift
//  TingFi
//
//  Q7-2 B5：SFBAudioEngineManager 家族（SFB 外壳）的副作用出口契约。
//
//  为什么：SFB 分支直接构造 AudioPlayer、读曲目元数据、建解码器、操作
//  AVAudioSession、起 Timer、sleep —— CI 没有真实解码器/音频设备，这些分支一条都
//  执行不到。把出口收进本文件后，测试注入替身即可真实执行 loadAndPlay / play /
//  pause / stop / seek / 进度推进 / DSD 会话配置 / DAC 判定。
//
//  口径与 B2–B4 一致：生产实现逐字转调原调用，seam 为 nil 落回系统实现，调用点零改动；
//  定时器/延时复用 B2 PlaybackTimerScheduling 与 B3 PlaybackWorkScheduling，
//  会话硬件复用 B3 AudioSessionDeviceControlling（这里只补 SFB 需要的路由详情）。
import AVFoundation
import Foundation
import SFBAudioEngine

// MARK: - 探测结果

/// 一次曲目探测的客观事实：生产由 SFBTrack + 解码器给出，测试由替身直接给。
struct SFBProbedMedia {
    var track: SFBTrack?
    var url: URL
    var trackDuration: TimeInterval
    var trackSampleRate: Double
    var trackFrameLength: Int64
    var processingFormat: AVAudioFormat
    var sourceFormat: AVAudioFormat
    var decoderLength: Int64
    var decoderOpenError: (any Error)?
    /// 生产：交给 AudioPlayer；测试替身为 nil（不触碰真实解码器）。
    var decoder: (any PCMDecoding)?
}

/// 曲目元数据 + 解码器创建/打开（生产在后台 detached 执行 TagLib 读取）。
@MainActor
protocol SFBMediaProbing {
    /// nil = 该格式没有可用解码器（调用方按原语义抛 Unsupported audio format）。
    func probe(url: URL, enableDoP: Bool) async throws -> SFBProbedMedia?
}

/// SFB AudioPlayer 的播放面：生命周期、排段、格式兼容查询。
@MainActor
protocol SFBAudioPlayerControlling: AnyObject {
    var isPlaying: Bool { get }
    var currentTime: TimeInterval? { get }
    var queueIsEmpty: Bool { get }
    func play() throws
    func play(_ media: SFBProbedMedia) throws
    @discardableResult func pause() -> Bool
    func stop()
    func seek(frame: AVAudioFramePosition) -> Bool
    func seek(time: TimeInterval) -> Bool
    func enqueue(_ media: SFBProbedMedia) throws
    func clearQueue()
    func formatWillBeGaplessIfEnqueued(_ format: AVAudioFormat) -> Bool
}

enum SFBSeamError: Error {
    case missingDecoder
}

/// SFB 外壳注入集合。只由 SFBAudioEngineManager(dependencies:) 写入；生产实例恒 nil。
struct SFBEngineDependencies {
    /// 生产：AudioPlayer()；测试：替身（绝不构造真实 AudioPlayer）。
    var makePlayer: @MainActor () -> (any SFBAudioPlayerControlling)?
    var mediaProber: (any SFBMediaProbing)?
    var timers: (any PlaybackTimerScheduling)?
    #if os(iOS)
        var audioSession: (any SFBDecoderAudioSessionControlling)?
        var work: (any PlaybackWorkScheduling)?
    #endif
}

// MARK: - 生产实现

/// 生产播放面：SFB AudioPlayer 的方法签名与 ObjC 导入一致，只补 media 两个转调。
@MainActor
extension AudioPlayer: SFBAudioPlayerControlling {
    func play(_ media: SFBProbedMedia) throws {
        guard let decoder = media.decoder else { throw SFBSeamError.missingDecoder }
        try play(decoder)
    }

    func enqueue(_ media: SFBProbedMedia) throws {
        guard let decoder = media.decoder else { throw SFBSeamError.missingDecoder }
        try enqueue(decoder)
    }
}

/// 生产探测：SFBTrack（后台读元数据）+ 解码器创建 + open（失败照原语义继续）。
struct SystemSFBMediaProber: SFBMediaProbing {
    static let shared = SystemSFBMediaProber()

    func probe(url: URL, enableDoP: Bool) async throws -> SFBProbedMedia? {
        let track = await Task.detached(priority: .userInitiated) { SFBTrack(url: url) }.value
        guard let decoder = try track.decoder(enableDoP: enableDoP) else { return nil }
        var openError: (any Error)?
        do {
            try decoder.open()
        } catch {
            openError = error
        }
        return SFBProbedMedia(
            track: track,
            url: url,
            trackDuration: track.duration,
            trackSampleRate: track.sampleRate,
            trackFrameLength: track.frameLength,
            processingFormat: decoder.processingFormat,
            sourceFormat: decoder.sourceFormat,
            decoderLength: decoder.length,
            decoderOpenError: openError,
            decoder: decoder
        )
    }
}

#if os(iOS)
    /// 路由端口（外置 DAC 判定的输入）。
    struct SFBAudioRoutePort: Sendable {
        let portName: String
        let portType: AVAudioSession.Port
    }

    /// SFB 解码链的会话面：B3 契约 + 路由详情 / 当前缓冲时长（B3 未覆盖的两项）。
    protocol SFBDecoderAudioSessionControlling: AudioSessionDeviceControlling {
        var ioBufferDuration: TimeInterval { get }
        var routeOutputs: [SFBAudioRoutePort] { get }
        var routeInputs: [SFBAudioRoutePort] { get }
    }

    /// 生产会话：逐字转调 AVAudioSession.sharedInstance()（取值时机与改前一致）。
    struct SystemSFBDecoderAudioSession: SFBDecoderAudioSessionControlling {
        static let shared = SystemSFBDecoderAudioSession()

        private var session: AVAudioSession { AVAudioSession.sharedInstance() }

        var category: AVAudioSession.Category { session.category }
        var mode: AVAudioSession.Mode { session.mode }
        var sampleRate: Double { session.sampleRate }
        var isOtherAudioPlaying: Bool { session.isOtherAudioPlaying }
        var ioBufferDuration: TimeInterval { session.ioBufferDuration }
        var routeOutputPortTypes: [AVAudioSession.Port] { session.currentRoute.outputs.map(\.portType) }
        var routeOutputs: [SFBAudioRoutePort] {
            session.currentRoute.outputs.map { SFBAudioRoutePort(portName: $0.portName, portType: $0.portType) }
        }

        var routeInputs: [SFBAudioRoutePort] {
            session.currentRoute.inputs.map { SFBAudioRoutePort(portName: $0.portName, portType: $0.portType) }
        }

        func setCategory(
            _ category: AVAudioSession.Category,
            mode: AVAudioSession.Mode,
            options: AVAudioSession.CategoryOptions
        ) throws {
            try session.setCategory(category, mode: mode, options: options)
        }

        func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
            try session.setActive(active, options: options)
        }

        func setPreferredIOBufferDuration(_ duration: TimeInterval) throws {
            try session.setPreferredIOBufferDuration(duration)
        }

        func setPreferredSampleRate(_ sampleRate: Double) throws {
            try session.setPreferredSampleRate(sampleRate)
        }
    }
#endif

// MARK: - 注入出口解析（Q7-2 B5）

extension SFBAudioEngineManager {
    /// 播放面：注入优先，否则生产 AudioPlayer（延迟构造）。
    var playerServices: (any SFBAudioPlayerControlling)? { injectedPlayer ?? audioPlayer }

    /// 曲目探测：注入优先，否则 SFBTrack + 解码器。
    var mediaProber: any SFBMediaProbing { injectedDependencies?.mediaProber ?? SystemSFBMediaProber.shared }

    /// 定时器工厂：注入优先，否则系统定时器（B2 同一实现）。
    var timerServices: any PlaybackTimerScheduling { injectedDependencies?.timers ?? SystemPlaybackTimers.shared }

    #if os(iOS)
        /// 会话硬件：注入优先，否则系统 AVAudioSession。
        var sessionServices: any SFBDecoderAudioSessionControlling {
            injectedDependencies?.audioSession ?? SystemSFBDecoderAudioSession.shared
        }

        /// 后台执行 / 延时：注入优先，否则全局队列 + Task.sleep（B3 同一实现）。
        var workServices: any PlaybackWorkScheduling {
            injectedDependencies?.work ?? SystemPlaybackWorkScheduler.shared
        }
    #endif
}
