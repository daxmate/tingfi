//
//  RecommendationSeededRandom.swift
//  TingFi
//
//  确定性伪随机源（SplitMix64）：无系统熵、无时钟，跨进程可复现。
//
//  2026-12-11 从 RecommendationSeedSampler.swift 原样搬出（纯搬家，行为不变）：
//  电台（T13）与推荐种子抽样共用同一个随机源，禁止第二份实现。
//

import Foundation

/// SplitMix64：确定性伪随机源。
struct RecommendationSeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        // 全零种子会让首轮输出偏弱，混入常数扰动（不影响可复现性）。
        state = seed &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
