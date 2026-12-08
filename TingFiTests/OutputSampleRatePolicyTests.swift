//
//  OutputSampleRatePolicyTests.swift
//  TingFiTests
//
//  采样率匹配判定层表驱动单测（2026-12-09 采样率匹配批）。
//
//  只测纯函数 OutputSampleRatePolicy.decide：不支持 / 相同 / 关闭 / 正常切换 /
//  曲目未知 / 设备未知 / 容差边界。设备 IO 与播放链不在这里（真机验收）。
//

import Foundation
import Testing

@testable import TingFi

@Suite("输出采样率匹配判定")
struct OutputSampleRatePolicyTests {
    /// 表驱动用例：输入 → 期望动作。
    private struct Case {
        let name: String
        let trackRate: Double?
        let deviceRate: Double?
        let supported: [Double]
        let enabled: Bool
        let expected: OutputSampleRateDecision
    }

    private static let standardRates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]

    private static let cases: [Case] = [
        Case(
            name: "关闭 → 不动设备（即使支持且不同）",
            trackRate: 96_000,
            deviceRate: 48_000,
            supported: standardRates,
            enabled: false,
            expected: .none(.disabled)
        ),
        Case(
            name: "设备不支持曲目采样率 → 不切",
            trackRate: 352_800,
            deviceRate: 48_000,
            supported: standardRates,
            enabled: true,
            expected: .none(.unsupported)
        ),
        Case(
            name: "设备已是该采样率 → 跳过无谓切换",
            trackRate: 44_100,
            deviceRate: 44_100,
            supported: standardRates,
            enabled: true,
            expected: .none(.alreadyMatched)
        ),
        Case(
            name: "正常切换：48k → 96k",
            trackRate: 96_000,
            deviceRate: 48_000,
            supported: standardRates,
            enabled: true,
            expected: .switchTo(96_000)
        ),
        Case(
            name: "正常切换：44.1k → 192k",
            trackRate: 192_000,
            deviceRate: 44_100,
            supported: standardRates,
            enabled: true,
            expected: .switchTo(192_000)
        ),
        Case(
            name: "曲目采样率未知（nil）→ 不切",
            trackRate: nil,
            deviceRate: 48_000,
            supported: standardRates,
            enabled: true,
            expected: .none(.noTrackRate)
        ),
        Case(
            name: "曲目采样率 0（扫描未落地）→ 不切",
            trackRate: 0,
            deviceRate: 48_000,
            supported: standardRates,
            enabled: true,
            expected: .none(.noTrackRate)
        ),
        Case(
            name: "拿不到设备 → 不切",
            trackRate: 96_000,
            deviceRate: nil,
            supported: standardRates,
            enabled: true,
            expected: .none(.noDevice)
        ),
        Case(
            name: "支持列表为空 → 不切",
            trackRate: 96_000,
            deviceRate: 48_000,
            supported: [],
            enabled: true,
            expected: .none(.unsupported)
        ),
        Case(
            name: "容差内视为同档（48k vs 48000.4）",
            trackRate: 48_000,
            deviceRate: 48_000.4,
            supported: standardRates,
            enabled: true,
            expected: .none(.alreadyMatched)
        ),
        Case(
            name: "容差外视为不同档（48k vs 48002）",
            trackRate: 48_000,
            deviceRate: 48_002,
            supported: standardRates,
            enabled: true,
            expected: .switchTo(48_000)
        ),
        Case(
            name: "曲目 44.1k、设备 44.1k 但列表里只有 48k → 不支持",
            trackRate: 44_100,
            deviceRate: 44_100,
            supported: [48_000],
            enabled: true,
            expected: .none(.unsupported)
        ),
    ]

    @Test("表驱动：全部判定用例")
    func tableDriven() {
        for testCase in Self.cases {
            let actual = OutputSampleRatePolicy.decide(
                trackRate: testCase.trackRate,
                deviceRate: testCase.deviceRate,
                supportedRates: testCase.supported,
                enabled: testCase.enabled
            )
            #expect(actual == testCase.expected, "\(testCase.name)：期望 \(testCase.expected)，实际 \(actual)")
        }
    }

    @Test("每种跳过原因都有可读日志文案（互不相同、非空）")
    func skipReasonLogText() {
        let reasons: [OutputSampleRateSkipReason] = [.disabled, .noTrackRate, .noDevice, .unsupported, .alreadyMatched]
        let texts = reasons.map(\.logText)
        #expect(texts.allSatisfy { !$0.isEmpty })
        #expect(Set(texts).count == reasons.count)
    }

    @Test("关闭优先于一切（即使其它输入都满足切换条件）")
    func disabledWins() {
        let decision = OutputSampleRatePolicy.decide(
            trackRate: 96_000,
            deviceRate: 48_000,
            supportedRates: [48_000, 96_000],
            enabled: false
        )
        #expect(decision == .none(.disabled))
    }
}
