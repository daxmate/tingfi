//
//  PlayerEngineNowPlayingServices.swift
//  TingFi
//
//  Q7 第二阶段 B4：Now Playing 家族（+NowPlaying / +Artwork / +ArtworkID3 /
//  +Widget）的副作用出口契约（唯一注入入口的加法面）。
//
//  macOS 的 +NowPlaying+Mac 本批不改：该文件整体在 `#if os(macOS)` 内，iOS 覆盖率
//  报告里没有它的可执行行，改动会让 coverage-gate 的 diff 判据直接 fail-closed
//  （"不在覆盖率报告里"）。Mac 侧出口注入需先有 gate 口径（见交付说明）。
//
//  为什么：锁屏 / 控制中心 / CarPlay 的元数据发布与遥控命令直接落在
//  MPNowPlayingInfoCenter / MPRemoteCommandCenter 上，封面解析直接读盘并调
//  ArtworkManager，小组件刷新直接调 WidgetCenter —— 模拟器测试既不该改系统
//  媒体中心，也不该起真实下载 / 定时器。把出口抽成协议后，测试注入替身即可
//  真实执行发布、命令分发、封面分支与小组件快照的每条分支。
//
//  设计口径与 B2/B3 一致：
//    · 生产实现逐字转调原调用（系统中心 / ArtworkManager / WidgetCenter）；
//    · 注入缝为 nil 时（生产实例）落回系统实现，调用点零改动；
//    · 只收「副作用出口」，字典拼装（NowPlayingInfoBuilder）与文案/图标不动。
//
// target: ios-only
//
import Foundation
import MediaPlayer

// MARK: - 锁屏 / 控制中心信息出口

/// `MPNowPlayingInfoCenter` 的读写出口（iOS 锁屏/控制中心/CarPlay，macOS 媒体面板）。
@MainActor
protocol NowPlayingInfoCenterPublishing: AnyObject {
    var nowPlayingInfo: [String: Any]? { get set }
    var playbackState: MPNowPlayingPlaybackState { get set }
}

/// 生产实现：逐字读写 `MPNowPlayingInfoCenter.default()`（取值时机与改前一致）。
@MainActor
final class SystemNowPlayingInfoCenter: NowPlayingInfoCenterPublishing {
    static let shared = SystemNowPlayingInfoCenter()

    var nowPlayingInfo: [String: Any]? {
        get { MPNowPlayingInfoCenter.default().nowPlayingInfo }
        set { MPNowPlayingInfoCenter.default().nowPlayingInfo = newValue }
    }

    var playbackState: MPNowPlayingPlaybackState {
        get { MPNowPlayingInfoCenter.default().playbackState }
        set { MPNowPlayingInfoCenter.default().playbackState = newValue }
    }
}

// MARK: - 遥控命令装配出口

/// 遥控命令处理器：锁屏 / 控制中心 / 车机 / 耳机线控的实际动作。
/// 类型层面 `Sendable`，装配侧可安全交给系统回调队列。
struct NowPlayingRemoteCommandHandlers: Sendable {
    var play: @MainActor @Sendable () async -> Void
    var pause: @MainActor @Sendable () async -> Void
    var togglePlayPause: @MainActor @Sendable () async -> Void
    var nextTrack: @MainActor @Sendable () async -> Void
    var previousTrack: @MainActor @Sendable () async -> Void
    var seek: @MainActor @Sendable (TimeInterval) async -> Void
}

/// 遥控命令装配出口：注册处理器 + 启用命令（两端命令集合不同，各自实现）。
@MainActor
protocol NowPlayingRemoteCommandInstalling {
    func install(_ handlers: NowPlayingRemoteCommandHandlers)
}

// MARK: - 封面解析 / 小组件出口（iOS）

#if os(iOS)
    /// 封面出口：缓存探测（ArtworkManager）/ 文件解析（AVAsset · FLAC · DSD · ID3）/
    /// 图像整形与 MPMediaItemArtwork 构造。
    @MainActor
    protocol NowPlayingArtworkSourcing: AnyObject {
        /// 缓存命中：图 + 来源标签（日志用）。
        func cachedArtworkDetail(for track: Track) async -> NowPlayingCachedArtwork?
        /// 从音频文件解析内嵌封面（ID3v2 APIC / FLAC PICTURE / AVAsset）。
        func extractArtwork(for track: Track) async throws -> MPMediaItemArtwork?
        /// 图 → MPMediaItemArtwork（boundsSize + 纯函数 handler）。
        func makeArtwork(from image: UIImage) -> MPMediaItemArtwork
        /// 无封面占位图（发布永不为空）。
        var nowPlayingPlaceholderArtwork: MPMediaItemArtwork { get }
    }

    /// 缓存命中结果（来源标签用于发布日志）。
    struct NowPlayingCachedArtwork {
        let image: UIImage
        let source: String
    }

    /// 小组件快照出口：封面取图 / PNG 编码 / 写盘 + 刷新 / 清空。
    @MainActor
    protocol HomeWidgetSnapshotPublishing: AnyObject {
        func artworkImage(for track: Track) async -> UIImage?
        func encodePNG(_ image: UIImage) async -> Data?
        func publish(_ data: WidgetTrackData, artworkData: Data?) async
        func clearCurrentTrack()
    }
#endif

// MARK: - 注入缝集合

/// Now Playing 家族注入缝（Q7-2 B4）。nil = 生产：全部落回系统实现。
struct NowPlayingInjectionSeams {
    var infoCenter: (any NowPlayingInfoCenterPublishing)?
    var remoteCommands: (any NowPlayingRemoteCommandInstalling)?
    #if os(iOS)
        var artwork: (any NowPlayingArtworkSourcing)?
        var homeWidget: (any HomeWidgetSnapshotPublishing)?
    #endif
}

// MARK: - 注入出口解析（Q7-2 B4）

extension PlayerEngine {
    /// Now Playing 信息中心：注入优先，否则系统 `MPNowPlayingInfoCenter`。
    var nowPlayingCenter: any NowPlayingInfoCenterPublishing {
        nowPlayingSeams?.infoCenter ?? SystemNowPlayingInfoCenter.shared
    }

    /// 遥控命令装配：注入优先，否则系统 `MPRemoteCommandCenter`。
    var remoteCommandInstaller: any NowPlayingRemoteCommandInstalling {
        nowPlayingSeams?.remoteCommands ?? SystemNowPlayingRemoteCommands.shared
    }

    #if os(iOS)
        /// 封面出口：注入优先，否则引擎自身（ArtworkManager + 文件解析）。
        var artworkServices: any NowPlayingArtworkSourcing {
            nowPlayingSeams?.artwork ?? self
        }

        /// 小组件快照出口：注入优先，否则 WidgetDataManager + WidgetCenter。
        var widgetSnapshotServices: any HomeWidgetSnapshotPublishing {
            nowPlayingSeams?.homeWidget ?? SystemHomeWidgetSnapshotPublisher.shared
        }
    #endif
}
