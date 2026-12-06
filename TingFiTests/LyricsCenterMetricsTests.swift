//
//  LyricsCenterMetricsTests.swift
//  TingFiTests
//
//  歌词高亮行垂直居中的行高度量（LyricsCenterMetrics）锁值测试。
//  背景（2026-11-22）：切句后高亮行偏上，根因是字号 / padding 逐帧插值 + 同步 scrollTo；
//  修复后行高按目标档位落定，占位 = 视口一半 - 高亮行半高。本测试钉住档位取值与公式。
//

import Testing

@testable import TingFi
struct LyricsCenterMetricsFontSizeTests {
    @Test("普通模式字号档位：1.0 → 26 / 0.66 → 19 / 0.40 及更远 → 16")
    func normalTiers() {
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: false, fontScale: 1.0) == 26)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.66, karaoke: false, fontScale: 1.0) == 19)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.40, karaoke: false, fontScale: 1.0) == 16)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.20, karaoke: false, fontScale: 1.0) == 16)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.08, karaoke: false, fontScale: 1.0) == 16)
    }

    @Test("档位之间逐帧插值（视觉要求：高亮行平滑放大 / 缩小）")
    func interpolatesBetweenTiers() {
        // 0.66 → 1.0 的中点是 0.83：字号 19 + (26 - 19) / 2 = 22.5
        #expect(abs(LyricsCenterMetrics.fontSize(emphasis: 0.83, karaoke: false, fontScale: 1.0) - 22.5) < 0.001)
        // 0.40 → 0.66 的中点 0.53：16 + (19 - 16) / 2 = 17.5
        #expect(abs(LyricsCenterMetrics.fontSize(emphasis: 0.53, karaoke: false, fontScale: 1.0) - 17.5) < 0.001)
        // padding 同样插值：0.83 → 16 + (24 - 16) / 2 = 20
        #expect(abs(LyricsCenterMetrics.verticalPadding(emphasis: 0.83, karaoke: false) - 20) < 0.001)
    }

    @Test("跟唱字号档位：1.0 → 22 / 0.66 → 19")
    func karaokeTiers() {
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: true, fontScale: 1.0) == 22)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.66, karaoke: true, fontScale: 1.0) == 19)
    }

    @Test("字号 × fontScale：1.0 / 1.33（量化到 0.5pt）")
    func scaled() {
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: false, fontScale: 1.0) == 26)
        // 26 × 1.33 = 34.58 → 量化到最近的 0.5 整数倍 = 34.5
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: false, fontScale: 1.33) == 34.5)
    }

    @Test("阅读态字号 = 正常大小下一档（19）× fontScale（量化到 0.5pt）")
    func readingTier() {
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: false, reading: true, fontScale: 1.0) == 19)
        // 19 × 1.33 = 25.27 → 量化 = 25.5
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.66, karaoke: false, reading: true, fontScale: 1.33) == 25.5)
    }
}

struct LyricsCenterMetricsPaddingTests {
    @Test("普通模式 padding：1.0 → 24 / 0.66 及更远 → 16")
    func normalPadding() {
        #expect(LyricsCenterMetrics.verticalPadding(emphasis: 1.0, karaoke: false) == 24)
        #expect(LyricsCenterMetrics.verticalPadding(emphasis: 0.66, karaoke: false) == 16)
        #expect(LyricsCenterMetrics.verticalPadding(emphasis: 0.40, karaoke: false) == 16)
    }

    @Test("跟唱 padding 恒为 18")
    func karaokePadding() {
        #expect(LyricsCenterMetrics.verticalPadding(emphasis: 1.0, karaoke: true) == 18)
        #expect(LyricsCenterMetrics.verticalPadding(emphasis: 0.66, karaoke: true) == 18)
    }
}

struct LyricsCenterMetricsRowHalfHeightTests {
    @Test("行高 = ceil(字号 × 1.2)")
    func lineHeight() {
        #expect(LyricsCenterMetrics.lineHeight(fontSize: 26) == 32)
        #expect(LyricsCenterMetrics.lineHeight(fontSize: 19) == 23)
        #expect(LyricsCenterMetrics.lineHeight(fontSize: 22) == 27)
    }

    @Test("普通模式高亮行半高：26/19/16 档")
    func normalRows() {
        #expect(LyricsCenterMetrics.rowHalfHeight(emphasis: 1.0, karaoke: false, fontScale: 1.0) == 40)
        #expect(LyricsCenterMetrics.rowHalfHeight(emphasis: 0.66, karaoke: false, fontScale: 1.0) == 27.5)
        #expect(LyricsCenterMetrics.rowHalfHeight(emphasis: 0.40, karaoke: false, fontScale: 1.0) == 26)
    }

    @Test("跟唱高亮行半高：22/19 档")
    func karaokeRows() {
        #expect(LyricsCenterMetrics.rowHalfHeight(emphasis: 1.0, karaoke: true, fontScale: 1.0) == 31.5)
        #expect(LyricsCenterMetrics.rowHalfHeight(emphasis: 0.66, karaoke: true, fontScale: 1.0) == 29.5)
    }

    @Test("fontScale 1.33 高亮行半高")
    func scaledRows() {
        // 26 × 1.33 = 34.58 → ceil(41.496) = 42；(42 + 48)/2 = 45
        #expect(LyricsCenterMetrics.rowHalfHeight(emphasis: 1.0, karaoke: false, fontScale: 1.33) == 45)
    }
}

struct LyricsCenterMetricsTopInsetTests {
    @Test("常规视口：视口一半 - 行半高")
    func regularViewport() {
        #expect(LyricsCenterMetrics.topInset(viewportHeight: 400, rowHalfHeight: 40) == 160)
        #expect(LyricsCenterMetrics.topInset(viewportHeight: 300, rowHalfHeight: 31.5) == 118.5)
    }

    @Test("小视口 / 刚好装下高亮行：归零")
    func tinyViewport() {
        #expect(LyricsCenterMetrics.topInset(viewportHeight: 80, rowHalfHeight: 40) == 0)
        #expect(LyricsCenterMetrics.topInset(viewportHeight: 60, rowHalfHeight: 40) == 0)
    }
}

// MARK: - 字号量化（2026-12-06：封顶 CoreText 字体 / 字形缓存）

struct LyricsCenterMetricsFontQuantizationTests {
    /// 端点必须保持：量化不得把现有静态档位挪走（fontScale = 1.0 时档位本身就是 0.5 的整数倍）。
    @Test("端点保持：普通 1.0 → 26 / 0.66 → 19 / 0.40 → 16；跟唱 1.0 → 22 / 0.66 → 19（fontScale 1.0）")
    func endpointsPreserved() {
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: false, fontScale: 1.0) == 26)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.66, karaoke: false, fontScale: 1.0) == 19)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.40, karaoke: false, fontScale: 1.0) == 16)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: true, fontScale: 1.0) == 22)
        #expect(LyricsCenterMetrics.fontSize(emphasis: 0.66, karaoke: true, fontScale: 1.0) == 19)
        // 阅读态同样落在 19
        #expect(LyricsCenterMetrics.fontSize(emphasis: 1.0, karaoke: false, reading: true, fontScale: 1.0) == 19)
    }

    /// fontScale 非整数时端点会落在步长之间：先乘 fontScale 再量化（任务口径），
    /// 因此偏移不超过半个步长（0.25pt）。
    @Test("端点 × fontScale 1.3：乘完再量化，偏移 ≤ 0.25pt")
    func endpointsScaled() {
        let quantum = LyricsCenterMetrics.fontSizeQuantum
        let cases: [(Double, Bool, CGFloat)] = [
            (1.0, false, 26 * 1.3),
            (0.66, false, 19 * 1.3),
            (0.40, false, 16 * 1.3),
            (1.0, true, 22 * 1.3),
            (0.66, true, 19 * 1.3),
        ]
        for (emphasis, karaoke, raw) in cases {
            let size = LyricsCenterMetrics.fontSize(emphasis: emphasis, karaoke: karaoke, fontScale: 1.3)
            #expect(abs(size - raw) <= quantum / 2 + 1e-9)
        }
    }

    /// 量化不只在端点成立：任意 emphasis × 任意 fontScale 的输出都必须是步长整数倍。
    @Test("任意 emphasis / fontScale 的输出都是 fontSizeQuantum 的整数倍")
    func alwaysQuantized() {
        let quantum = LyricsCenterMetrics.fontSizeQuantum
        for fontScale in [1.0, 1.3, 0.87, 1.15] as [CGFloat] {
            for step in 0 ... 100 {
                let emphasis = Double(step) / 100
                for karaoke in [false, true] {
                    for reading in [false, true] {
                        let size = LyricsCenterMetrics.fontSize(
                            emphasis: emphasis,
                            karaoke: karaoke,
                            reading: reading,
                            fontScale: fontScale
                        )
                        let steps = size / quantum
                        #expect(abs(steps - steps.rounded()) < 1e-6, "emphasis=\(emphasis) scale=\(fontScale) size=\(size)")
                    }
                }
            }
        }
    }

    /// 有界性（本次 bug 的回归防线）：CoreText 对**每个唯一字号**缓存一份字体 + 字形轮廓，
    /// 进程级不回收。修复前字号逐帧连续插值 → 唯一值无界（实测 11 分钟 +1,078 个 CGPath/分钟）；
    /// 量化后唯一值数 = 字号跨度 / 步长 + 1：
    ///   普通 16…26 跨 10pt → 上限 21；跟唱 19…22 跨 3pt → 上限 7。
    /// 这条断言钉的就是「CoreText 缓存条目上限」，不是视觉。
    @Test("有界性：emphasis 0→1 扫 1000 步，唯一字号数 ≤ 21（跟唱 ≤ 7）")
    func uniqueFontSizesBounded() {
        var normal = Set<CGFloat>()
        var karaoke = Set<CGFloat>()
        for step in 0 ... 1000 {
            let emphasis = Double(step) / 1000
            normal.insert(LyricsCenterMetrics.fontSize(emphasis: emphasis, karaoke: false, fontScale: 1.0))
            karaoke.insert(LyricsCenterMetrics.fontSize(emphasis: emphasis, karaoke: true, fontScale: 1.0))
        }
        // 16…26 每 0.5pt 一档 = 21 个（量化后的硬上限；修复前为 1001 个连续值）
        #expect(normal.count <= 21)
        #expect(normal.count == 21)
        #expect(karaoke.count <= 7)
    }
}

// MARK: - 次要行（译文 / 罗马音）字号量化（2026-12-06：封住残余 CoreText 缓存增长）

/// 译文 / 罗马音与主行同一口径：逐帧插值后量化到 `fontSizeQuantum`。
/// 背景：主行量化后真机仍在涨（TFPFont 86 → 112、CGFont 54 → 67），定位到
/// `LyricTranslationEmphasis.fontSize` 自带一张表且返回前未量化。
struct LyricsCenterMetricsSecondaryFontQuantizationTests {
    /// 翻译行（非罗马音）。
    private func translation(_ emphasis: Double, karaoke: Bool = false, reading: Bool = false, fontScale: CGFloat = 1.0) -> CGFloat {
        LyricsCenterMetrics.secondaryFontSize(
            emphasis: emphasis,
            karaoke: karaoke,
            reading: reading,
            fontScale: fontScale,
            roman: false
        )
    }

    /// 罗马音行。
    private func roman(_ emphasis: Double, karaoke: Bool = false, reading: Bool = false, fontScale: CGFloat = 1.0) -> CGFloat {
        LyricsCenterMetrics.secondaryFontSize(
            emphasis: emphasis,
            karaoke: karaoke,
            reading: reading,
            fontScale: fontScale,
            roman: true
        )
    }

    /// 端点必须保持：量化不得把现有静态档位挪走（fontScale = 1.0 时档位本身就是 0.5 的整数倍）。
    @Test("次要行端点保持：译文 16/14/13、罗马音 14/12/11、阅读态 14/12（fontScale 1.0）")
    func endpointsPreserved() {
        // 译文（普通）
        #expect(translation(1.0) == 16)
        #expect(translation(0.66) == 14)
        #expect(translation(0.20) == 13)
        // 罗马音（普通）：整体小一档
        #expect(roman(1.0) == 14)
        #expect(roman(0.66) == 12)
        #expect(roman(0.20) == 11)
        // 跟唱
        #expect(translation(1.0, karaoke: true) == 16)
        #expect(translation(0.66, karaoke: true) == 14)
        #expect(roman(1.0, karaoke: true) == 14)
        #expect(roman(0.66, karaoke: true) == 12)
        // 阅读态
        #expect(translation(1.0, reading: true) == 14)
        #expect(translation(0.66, reading: true) == 14)
        #expect(roman(1.0, reading: true) == 12)
        #expect(roman(0.66, reading: true) == 12)
    }

    /// 有界性（本次 bug 的回归防线）：emphasis 0→1 扫 1000 步，唯一字号数 ≤ 9。
    /// 译文 13…16 跨 3pt / 0.5 → 7 档；罗马音 11…14 → 7 档；跟唱各 5 档。取 9 留余量。
    @Test("有界性：译文 / 罗马音 emphasis 0→1 扫 1000 步，唯一字号数 ≤ 9")
    func uniqueFontSizesBounded() {
        for karaoke in [false, true] {
            for isRoman in [false, true] {
                var sizes = Set<CGFloat>()
                for step in 0 ... 1000 {
                    let emphasis = Double(step) / 1000
                    sizes.insert(LyricsCenterMetrics.secondaryFontSize(
                        emphasis: emphasis,
                        karaoke: karaoke,
                        reading: false,
                        fontScale: 1.0,
                        roman: isRoman
                    ))
                }
                // 量化后的硬上限（修复前为 1001 个连续值）：
                //   普通译文 13…16 → 7 档；普通罗马音 11…14 → 7 档；跟唱各 5 档。
                #expect(sizes.count <= 9, "karaoke=\(karaoke) roman=\(isRoman) 唯一字号 = \(sizes.count)")
                #expect(sizes.count == (karaoke ? 5 : 7), "karaoke=\(karaoke) roman=\(isRoman) 唯一字号 = \(sizes.count)")
            }
        }
    }

    /// 量化不只在端点成立：任意 emphasis × 任意 fontScale 的输出都必须是步长整数倍。
    @Test("次要行任意 emphasis / fontScale 的输出都是 fontSizeQuantum 的整数倍（含 fontScale 1.3）")
    func alwaysQuantized() {
        let quantum = LyricsCenterMetrics.fontSizeQuantum
        for fontScale in [1.0, 1.3, 0.87, 1.15] as [CGFloat] {
            for step in 0 ... 100 {
                let emphasis = Double(step) / 100
                for karaoke in [false, true] {
                    for reading in [false, true] {
                        for isRoman in [false, true] {
                            let size = LyricsCenterMetrics.secondaryFontSize(
                                emphasis: emphasis,
                                karaoke: karaoke,
                                reading: reading,
                                fontScale: fontScale,
                                roman: isRoman
                            )
                            let steps = size / quantum
                            #expect(
                                abs(steps - steps.rounded()) < 1e-6,
                                "emphasis=\(emphasis) scale=\(fontScale) karaoke=\(karaoke) reading=\(reading) roman=\(isRoman) size=\(size)"
                            )
                        }
                    }
                }
            }
        }
    }

    /// 阅读态 × fontScale 非整数：读之前 14 / 12 会落在步长之间（14 × 1.3 = 18.2 → 18.0；12 × 1.3 = 15.6 → 15.5）。
    @Test("次要行阅读态 × fontScale 1.3：量化到最近步长")
    func readingScaled() {
        #expect(translation(1.0, reading: true, fontScale: 1.3) == 18.0)
        #expect(roman(1.0, reading: true, fontScale: 1.3) == 15.5)
    }
}
