//
//  OutputSampleRatePolicy.swift
//  TingFi
//
//  输出设备采样率匹配的**纯判定层**（2026-12-09 采样率匹配批）。
//
//  为什么单独成文件且不 import CoreAudio：判定逻辑要被 iOS 单测直接跑
//  （TingFiTests/OutputSampleRatePolicyTests.swift），设备 IO 留在
//  `OutputDeviceSampleRate.swift`（macOS 专属）。本文件两端都编译。
//
//  输入：曲目采样率 / 设备当前标称采样率 / 设备支持列表 / 开关状态
//  输出：不动作（带原因，调用方记日志）或切到某个采样率
//

import Foundation

/// 一次切歌时对输出设备采样率的决策结果。
enum OutputSampleRateDecision: Equatable {
    case none(OutputSampleRateSkipReason)
    case switchTo(Double)
}

/// 「不切换」的原因——只用于日志，不参与行为。
enum OutputSampleRateSkipReason: String, Equatable {
    /// 设置里关掉了
    case disabled
    /// 曲目采样率未知（0 / nil / 非有限值）
    case noTrackRate
    /// 拿不到当前输出设备（或设备没有标称采样率）
    case noDevice
    /// 设备支持列表里没有曲目采样率
    case unsupported
    /// 设备当前值已经等于目标值（不做无谓切换）
    case alreadyMatched

    var logText: String {
        switch self {
        case .disabled: return "设置已关闭"
        case .noTrackRate: return "曲目采样率未知"
        case .noDevice: return "拿不到输出设备"
        case .unsupported: return "设备不支持该采样率"
        case .alreadyMatched: return "设备已是该采样率"
        }
    }
}

enum OutputSampleRatePolicy {
    /// 判定容差（Hz）。设备标称值都是整数（44100 / 48000 …），
    /// 1 Hz 容差足以覆盖 Double 往返误差，又不会把相邻档位误判成同档。
    static let matchTolerance: Double = 1.0

    /// 该不该切、切到多少。
    ///
    /// 顺序即优先级：关闭 → 曲目未知 → 设备未知 → 不支持 → 已相同 → 切换。
    static func decide(
        trackRate: Double?,
        deviceRate: Double?,
        supportedRates: [Double],
        enabled: Bool
    ) -> OutputSampleRateDecision {
        guard enabled else { return .none(.disabled) }
        guard let trackRate, trackRate.isFinite, trackRate > 0 else { return .none(.noTrackRate) }
        guard let deviceRate, deviceRate.isFinite, deviceRate > 0 else { return .none(.noDevice) }
        guard let target = supportedRates.first(where: { abs($0 - trackRate) <= matchTolerance }) else {
            return .none(.unsupported)
        }
        guard abs(deviceRate - target) > matchTolerance else { return .none(.alreadyMatched) }
        return .switchTo(target)
    }
}
