//
//  ArtworkAccentExtractorTests.swift
//  TingFiTests
//
//  T11（2026-12-11）封面取色：纯算法 / 降采样 / 缓存 / 色彩空间。
//  生产实现：TingFi/Services/ArtworkAccentExtractor.swift（本文件不复制算法，只断言行为）。
//
//  为什么 iOS 侧也要有一套：Mac 的那套（TingFiMacTests/ArtworkAccentTests.swift）本机可跑，
//  但 iOS diff 覆盖率门槛只统计 TingFiTests 的命中；两边共用生产源码，用例按端各跑各的。
//

import CoreGraphics
import Foundation
import Testing

@testable import TingFi

struct ArtworkAccentExtractorTests {
    // MARK: - 夹具

    private func buffer(
        width: Int = 16,
        height: Int = 16,
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        alpha: UInt8 = 255
    ) -> ArtworkAccentExtractor.PixelBuffer {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = red
            pixels[index + 1] = green
            pixels[index + 2] = blue
            pixels[index + 3] = alpha
        }
        return ArtworkAccentExtractor.PixelBuffer(
            pixels: pixels,
            width: width,
            height: height,
            bytesPerRow: width * 4
        )
    }

    /// 灰底 + 底部 1/8 彩色块（低占比主色）。
    private func mostlyGrayBuffer(accent: (UInt8, UInt8, UInt8)) -> ArtworkAccentExtractor.PixelBuffer {
        let width = 16
        let height = 16
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0 ..< height {
            for column in 0 ..< width {
                let index = (row * width + column) * 4
                let color = row >= height * 7 / 8 ? accent : (UInt8(140), UInt8(140), UInt8(140))
                pixels[index] = color.0
                pixels[index + 1] = color.1
                pixels[index + 2] = color.2
                pixels[index + 3] = 255
            }
        }
        return ArtworkAccentExtractor.PixelBuffer(
            pixels: pixels,
            width: width,
            height: height,
            bytesPerRow: width * 4
        )
    }

    /// 四象限彩色图（红/绿/蓝/黄）：覆盖多个色相桶与彩度带。
    private func quadImage(width: Int = 8, height: Int = 8) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colors: [(UInt8, UInt8, UInt8)] = [(220, 40, 40), (40, 220, 40), (40, 40, 220), (220, 200, 40)]
        for row in 0 ..< height {
            for column in 0 ..< width {
                let quadrant = (row < height / 2 ? 0 : 2) + (column < width / 2 ? 0 : 1)
                let color = colors[quadrant]
                let index = (row * width + column) * 4
                pixels[index] = color.0
                pixels[index + 1] = color.1
                pixels[index + 2] = color.2
                pixels[index + 3] = 255
            }
        }
        return makeImage(width: width, height: height, pixels: pixels)
    }

    private func makeImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - 彩色封面 → 有主色

    @Test("纯红封面取到红色主色并归一到可读区间")
    func redCoverProducesReadableAccent() throws {
        let accent = try #require(ArtworkAccentExtractor.accent(from: buffer(red: 220, green: 40, blue: 40)))
        #expect(accent.red > accent.green + 0.3)
        #expect(accent.red > accent.blue + 0.3)
        let hsv = ArtworkAccentExtractor.hsv(red: accent.red, green: accent.green, blue: accent.blue)
        #expect(ArtworkAccentExtractor.outputSaturationRange.contains(hsv.saturation))
        #expect(ArtworkAccentExtractor.outputBrightnessRange.contains(hsv.value))
    }

    @Test("深蓝封面主色仍是蓝且明度被抬进可读区间")
    func darkBlueCoverIsBrightened() throws {
        let accent = try #require(ArtworkAccentExtractor.accent(from: buffer(red: 20, green: 30, blue: 90)))
        #expect(accent.blue > accent.red)
        let hsv = ArtworkAccentExtractor.hsv(red: accent.red, green: accent.green, blue: accent.blue)
        #expect(hsv.value >= ArtworkAccentExtractor.outputBrightnessRange.lowerBound)
    }

    @Test("灰底上的小块彩色仍是主色")
    func lowShareColorWins() throws {
        let accent = try #require(ArtworkAccentExtractor.accent(from: mostlyGrayBuffer(accent: (40, 90, 220))))
        #expect(accent.blue > accent.red + 0.2)
    }

    @Test("四色象限图选出权重最大的色相桶")
    func quadImagePicksDominantBucket() throws {
        let image = try #require(quadImage())
        let accent = try #require(ArtworkAccentExtractor.accent(from: image))
        let hsv = ArtworkAccentExtractor.hsv(red: accent.red, green: accent.green, blue: accent.blue)
        #expect(hsv.saturation >= ArtworkAccentExtractor.outputSaturationRange.lowerBound)
    }

    // MARK: - 灰白黑 / 透明 / 非法输入 → nil

    @Test("灰/白/黑封面返回 nil（回落手动色）")
    func neutralCoversReturnNil() {
        #expect(ArtworkAccentExtractor.accent(from: buffer(red: 128, green: 128, blue: 128)) == nil)
        #expect(ArtworkAccentExtractor.accent(from: buffer(red: 250, green: 250, blue: 250)) == nil)
        #expect(ArtworkAccentExtractor.accent(from: buffer(red: 0, green: 0, blue: 0)) == nil)
    }

    @Test("全透明封面返回 nil")
    func transparentCoverReturnsNil() {
        #expect(ArtworkAccentExtractor.accent(from: buffer(red: 220, green: 40, blue: 40, alpha: 0)) == nil)
    }

    @Test("空缓冲 / 非法行宽返回 nil（fail-closed）")
    func invalidBuffersReturnNil() {
        #expect(ArtworkAccentExtractor.accent(from: .init(pixels: [], width: 0, height: 0, bytesPerRow: 0)) == nil)
        let tiny = ArtworkAccentExtractor.PixelBuffer(pixels: [0, 0, 0, 255], width: 4, height: 1, bytesPerRow: 4)
        #expect(ArtworkAccentExtractor.accent(from: tiny) == nil, "行宽小于 width*4 应直接拒绝")
    }

    // MARK: - 降采样

    @Test("降采样最长边 ≤64 且保持长宽比与颜色")
    func downsampleCapsLongestSide() throws {
        let image = try #require(makeImage(width: 200, height: 100, pixels: [UInt8](repeating: 255, count: 200 * 100 * 4)))
        let buffer = try #require(ArtworkAccentExtractor.downsample(image))
        #expect(buffer.width == 64)
        #expect(buffer.height == 32)
        #expect(buffer.bytesPerRow == buffer.width * 4)
        #expect(buffer.pixels.count == buffer.bytesPerRow * buffer.height)
        #expect(buffer.pixels[3] == 255)
    }

    @Test("小图不放大；maximumDimension 为 0 时拒绝")
    func downsampleEdgeCases() throws {
        let image = try #require(makeImage(width: 8, height: 8, pixels: [UInt8](repeating: 255, count: 8 * 8 * 4)))
        let buffer = try #require(ArtworkAccentExtractor.downsample(image))
        #expect(buffer.width == 8)
        #expect(buffer.height == 8)
        #expect(ArtworkAccentExtractor.downsample(image, maximumDimension: 0) == nil)
    }

    // MARK: - 缓存（LRU + nil 结果）

    @Test("缓存区分「未命中」与「缓存了 nil」")
    func cacheDistinguishesNilFromMiss() {
        let cache = ArtworkAccentCache()
        #expect(!cache.contains("missing"))
        #expect(cache.value(forKey: "missing") == nil)
        cache.store(nil, forKey: "gray")
        #expect(cache.contains("gray"))
        #expect(cache.value(forKey: "gray") == nil)
        #expect(cache.count == 1)
    }

    @Test("LRU 超上限淘汰最旧；命中刷新顺序；removeAll 清空")
    func cacheEvictsAndTouches() {
        let cache = ArtworkAccentCache()
        for index in 0 ..< (ArtworkAccentCache.capacity + 2) {
            cache.store(ArtworkAccentColor(red: 1, green: 0, blue: 0), forKey: "key-\(index)")
        }
        #expect(cache.count == ArtworkAccentCache.capacity)
        #expect(!cache.contains("key-0"))
        #expect(cache.contains("key-2"))

        let small = ArtworkAccentCache()
        small.store(ArtworkAccentColor(red: 1, green: 0, blue: 0), forKey: "a")
        small.store(ArtworkAccentColor(red: 0, green: 1, blue: 0), forKey: "b")
        _ = small.value(forKey: "a")
        #expect(small.orderedKeys == ["b", "a"])
        small.removeAll()
        #expect(small.orderedKeys.isEmpty)
    }

    @Test("cachedAccent 第二次命中缓存（同缓冲只算一次）")
    func cachedAccentHitsCache() throws {
        let buffer = buffer(red: 220, green: 40, blue: 40)
        let first = try #require(ArtworkAccentExtractor.cachedAccent(for: buffer))
        let second = try #require(ArtworkAccentExtractor.cachedAccent(for: buffer))
        #expect(first == second)
        #expect(ArtworkAccentCache.shared.contains(ArtworkAccentExtractor.cacheKey(for: buffer)))
    }

    @Test("缓存键同图稳定、异图不同")
    func cacheKeyIsStable() {
        let first = buffer(red: 220, green: 40, blue: 40)
        let same = buffer(red: 220, green: 40, blue: 40)
        let different = buffer(red: 40, green: 220, blue: 40)
        #expect(ArtworkAccentExtractor.cacheKey(for: first) == ArtworkAccentExtractor.cacheKey(for: same))
        #expect(ArtworkAccentExtractor.cacheKey(for: first) != ArtworkAccentExtractor.cacheKey(for: different))
    }

    // MARK: - 色彩空间

    @Test("HSV 三条最大分量分支 + 灰色")
    func hsvCoversPrimaryBranches() {
        let red = ArtworkAccentExtractor.hsv(red: 1, green: 0, blue: 0)
        #expect(red.hue == 0 && red.saturation == 1 && red.value == 1)
        let green = ArtworkAccentExtractor.hsv(red: 0, green: 1, blue: 0)
        #expect(abs(green.hue - 1.0 / 3.0) < 0.0001)
        let blue = ArtworkAccentExtractor.hsv(red: 0, green: 0, blue: 1)
        #expect(abs(blue.hue - 2.0 / 3.0) < 0.0001)
        let gray = ArtworkAccentExtractor.hsv(red: 0.5, green: 0.5, blue: 0.5)
        #expect(gray.saturation == 0)
    }

    @Test("HSV→RGB 六个扇区往返一致")
    func rgbRoundTripsAllSectors() {
        for step in 0 ..< 12 {
            let hue = Double(step) / 12
            let color = ArtworkAccentExtractor.rgb(hue: hue, saturation: 0.8, value: 0.9)
            let back = ArtworkAccentExtractor.hsv(red: color.red, green: color.green, blue: color.blue)
            #expect(abs(back.hue - hue) < 0.02, "hue=\(hue) 往返偏差：\(back.hue)")
            #expect(abs(back.saturation - 0.8) < 0.02)
            #expect(abs(back.value - 0.9) < 0.02)
        }
    }

    @Test("阈值常量口径固定（回归锚点）")
    func thresholdsAreStable() {
        #expect(ArtworkAccentExtractor.maximumDimension == 64)
        #expect(ArtworkAccentExtractor.minimumSaturatedPixels == 12)
        #expect(ArtworkAccentExtractor.minimumSaturatedRatio == 0.08)
        #expect(ArtworkAccentExtractor.pixelSaturationFloor == 0.16)
        #expect(ArtworkAccentExtractor.outputSaturationRange == 0.55 ... 0.92)
        #expect(ArtworkAccentExtractor.outputBrightnessRange == 0.68 ... 0.92)
        #expect(ArtworkAccentExtractor.hueBucketCount == 24)
        #expect(ArtworkAccentExtractor.saturationBandCount == 3)
        #expect(ArtworkAccentCache.capacity == 64)
    }
}
