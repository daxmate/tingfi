//
//  FormatCapabilityNote.swift
//  TingFi
//
//  播放页/设置页共用的格式能力说明（T6）。判定在 PlaybackFormatCapability（唯一入口），
//  这里只负责把缺口映射成最短文案并上屏。
//

import SwiftUI

struct FormatCapabilityNote: View {
    let pathExtension: String

    var body: some View {
        if let text = Self.text(for: PlaybackFormatCapability.limitations(forPathExtension: pathExtension)) {
            Text(text)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
    }

    /// 缺口 → 文案（nil = 该格式无缺口，不上屏）。
    static func text(for limitations: PlaybackFormatLimitations) -> String? {
        switch (limitations.crossfadeUnsupported, limitations.gaplessUnsupported) {
        case (true, true): return Localized.formatLimitedBoth
        case (true, false): return Localized.formatLimitedCrossfade
        case (false, true): return Localized.formatLimitedGapless
        case (false, false): return nil
        }
    }
}
