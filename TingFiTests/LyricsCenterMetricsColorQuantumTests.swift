//
//  LyricsCenterMetricsColorQuantumTests.swift
//  TingFiTests
//
//  歌词颜色量化（LyricsCenterMetrics.quantizedColorFraction / quantizedAlpha）的锁值测试。
//  背景（2026-12-07 真机实测）：播放两分钟 CGPath +485 / CTRun +85 / NSCTFont +70 / StringDrawing +69，
//  与播放 tick（4 次/秒 × 120s = 480）一一对应 —— 字号量化后，逐帧变化的**颜色 / alpha** 仍是
//  「字体 + 颜色」文本渲染缓存的无界来源。修法：把连续插值的 alpha / 混色 fraction 量化到 1/32 台阶，
//  唯一颜色数从无穷压到 ≤ 33。本文件钉的是「量化口径」，不是视觉。
//

import Testing

@testable import TingFi

/// 0…1 连续采样 10,000 个点（含两端）。
private let colorSamples: [CGFloat] = (0 ... 10000).map { CGFloat($0) / 10000 }
/// 同一批采样点的 Double 版本。
private let alphaSamples: [Double] = (0 ... 10000).map { Double($0) / 10000 }

// MARK: - 混色 fraction（CGFloat）

struct LyricsCenterMetricsColorFractionQuantumTests {
    /// 有界性（本次 bug 的回归防线）：唯一颜色数必须 ≤ 33（0/32 … 32/32），且不能退化成常量。
    /// 修复前逐帧连续值 → 10,001 个不同 fraction。
    @Test("输出集合有界：0…1 采样 10,000 点，唯一值数 ≤ 33 且 > 1")
    func uniqueValuesBounded() {
        let values = Set(colorSamples.map { LyricsCenterMetrics.quantizedColorFraction($0) })
        #expect(values.count <= 33, "唯一值数 = \(values.count)")
        #expect(values.count > 1, "退化成常量，量化没生效")
    }

    /// 每档对齐：所有输出都落在 1/32 网格上（否则缓存键仍然发散）。
    @Test("每档对齐：所有输出满足 abs(v * 32 - round(v * 32)) < 1e-9")
    func alignedToQuantum() {
        for value in colorSamples {
            let steps = LyricsCenterMetrics.quantizedColorFraction(value) * 32
            #expect(abs(steps - steps.rounded()) < 1e-9, "value=\(value) steps=\(steps)")
        }
    }

    /// 端点精确 + 越界 clamp：端点被挪动会改变现有静态档位的颜色。
    @Test("端点精确：0 → 0、1 → 1；越界 clamp：-0.5 → 0、1.5 → 1")
    func endpointsAndClamp() {
        #expect(LyricsCenterMetrics.quantizedColorFraction(0) == 0)
        #expect(LyricsCenterMetrics.quantizedColorFraction(1) == 1)
        #expect(LyricsCenterMetrics.quantizedColorFraction(-0.5) == 0)
        #expect(LyricsCenterMetrics.quantizedColorFraction(1.5) == 1)
    }

    /// 单调不减：量化不得引入抖动反转（否则颜色会随进度回跳）。
    @Test("单调不减：相邻采样点输出不下降")
    func monotonicNonDecreasing() {
        var previous = LyricsCenterMetrics.quantizedColorFraction(colorSamples[0])
        for value in colorSamples {
            let current = LyricsCenterMetrics.quantizedColorFraction(value)
            #expect(current >= previous, "value=\(value) current=\(current) previous=\(previous)")
            previous = current
        }
    }

    /// 无 NaN / inf：输出要能直接喂给 Color / 混色。
    @Test("无 NaN / inf")
    func finiteOutput() {
        for value in colorSamples {
            #expect(LyricsCenterMetrics.quantizedColorFraction(value).isFinite)
        }
    }
}

// MARK: - alpha（Double，供 .opacity）

struct LyricsCenterMetricsAlphaQuantumTests {
    /// 同上一套断言，独立一遍（两条入口各自锁死，互不代偿）。
    @Test("输出集合有界：0…1 采样 10,000 点，唯一值数 ≤ 33 且 > 1")
    func uniqueValuesBounded() {
        let values = Set(alphaSamples.map { LyricsCenterMetrics.quantizedAlpha($0) })
        #expect(values.count <= 33, "唯一值数 = \(values.count)")
        #expect(values.count > 1, "退化成常量，量化没生效")
    }

    @Test("每档对齐：所有输出满足 abs(v * 32 - round(v * 32)) < 1e-9")
    func alignedToQuantum() {
        for value in alphaSamples {
            let steps = LyricsCenterMetrics.quantizedAlpha(value) * 32
            #expect(abs(steps - steps.rounded()) < 1e-9, "value=\(value) steps=\(steps)")
        }
    }

    @Test("端点精确：0 → 0、1 → 1；越界 clamp：-0.5 → 0、1.5 → 1")
    func endpointsAndClamp() {
        #expect(LyricsCenterMetrics.quantizedAlpha(0) == 0)
        #expect(LyricsCenterMetrics.quantizedAlpha(1) == 1)
        #expect(LyricsCenterMetrics.quantizedAlpha(-0.5) == 0)
        #expect(LyricsCenterMetrics.quantizedAlpha(1.5) == 1)
    }

    @Test("单调不减：相邻采样点输出不下降")
    func monotonicNonDecreasing() {
        var previous = LyricsCenterMetrics.quantizedAlpha(alphaSamples[0])
        for value in alphaSamples {
            let current = LyricsCenterMetrics.quantizedAlpha(value)
            #expect(current >= previous, "value=\(value) current=\(current) previous=\(previous)")
            previous = current
        }
    }

    @Test("无 NaN / inf")
    func finiteOutput() {
        for value in alphaSamples {
            #expect(LyricsCenterMetrics.quantizedAlpha(value).isFinite)
        }
    }
}
