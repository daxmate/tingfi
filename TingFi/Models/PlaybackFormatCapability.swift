//
//  PlaybackFormatCapability.swift
//  TingFi
//
//  播放格式能力门（T6 唯一入口）：哪些格式不支持交叉淡化 / 无缝播放。
//
//  口径（2026-12-10 拍板：引擎不动，只做 UI 明示）——判定依据全部来自现有引擎代码：
//    · 交叉淡化：资格判定要求下一首 `nextTrackIsNative`（= `!SFBAudioEngineManager.canHandle`）
//      且当前曲不是 SFB / 解码路由；ogg / opus / ape 走解码路由、dsf / dff 走 SFB DSD
//      ⇒ **两端都不支持**（PlayerEngine+Crossfade.swift、DecodedCrossfadeGate）。
//    · 无缝播放：iOS 没有 SFB 预排、解码与 DSD 路由一律不预排 ⇒ 不支持；
//      macOS 走 SFB 队列，同采样率/声道/布局的相邻曲目仍可无缝
//      （SFBAudioPlayer::formatWillBeGaplessIfEnqueued 只比渲染格式）
//      ⇒ macOS 上这几种格式**不禁**无缝，只禁淡化。
//
//  新增/调整格式只改本文件，视图与设置页一律读它，不得各自写 if。
//

import Foundation

/// 某格式的播放能力缺口（`false` = 支持）。
struct PlaybackFormatLimitations: Equatable {
    let crossfadeUnsupported: Bool
    let gaplessUnsupported: Bool

    var isEmpty: Bool {
        !crossfadeUnsupported && !gaplessUnsupported
    }
}

enum PlaybackFormatCapability {
    /// 不支持交叉淡化的扩展名（小写、不带点）：解码路由 + SFB DSD 全集。
    static let crossfadeUnsupportedExtensions: Set<String> = ["ogg", "opus", "ape", "dsf", "dff"]

    static func limitations(forPathExtension pathExtension: String) -> PlaybackFormatLimitations {
        let ext = pathExtension.lowercased()
        guard crossfadeUnsupportedExtensions.contains(ext) else {
            return PlaybackFormatLimitations(crossfadeUnsupported: false, gaplessUnsupported: false)
        }
        return PlaybackFormatLimitations(
            crossfadeUnsupported: true,
            gaplessUnsupported: seamlessGaplessUnavailable
        )
    }

    static func limitations(forPath path: String) -> PlaybackFormatLimitations {
        limitations(forPathExtension: (path as NSString).pathExtension)
    }

    static func supportsCrossfade(forPathExtension pathExtension: String) -> Bool {
        !limitations(forPathExtension: pathExtension).crossfadeUnsupported
    }

    static func supportsSeamlessGapless(forPathExtension pathExtension: String) -> Bool {
        !limitations(forPathExtension: pathExtension).gaplessUnsupported
    }

    #if os(macOS)
        /// macOS：SFB 队列对同格式相邻曲目仍可无缝（见文件头证据）。
        private static let seamlessGaplessUnavailable = false
    #else
        /// iOS：没有 SFB 预排，解码/DSD 路由不预排。
        private static let seamlessGaplessUnavailable = true
    #endif
}
