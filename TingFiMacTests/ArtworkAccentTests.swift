//
//  ArtworkAccentTests.swift
//  TingFiMacTests
//
//  T11（2026-12-11）封面取色算法：输入像素缓冲 → 输出强调色 / nil 的纯函数口径。
//  生产实现：TingFi/Services/ArtworkAccentExtractor.swift（本文件不复制算法，只断言行为）。
//
//  覆盖：彩色封面取到主色、灰/白/黑/全透明封面回落 nil、低占比彩色仍可命中、
//  深色封面归一化到可读区间、按封面缓存（含 nil 结果）与 LRU 淘汰、降采样尺寸上限。
//

import CoreGraphics
import XCTest

final class ArtworkAccentTests: XCTestCase {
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

    /// 灰底 + 右下角 12.5% 彩色块（验证低占比主色也能命中）。
    private func mostlyGrayBuffer(accent: (UInt8, UInt8, UInt8)) -> ArtworkAccentExtractor.PixelBuffer {
        let width = 16
        let height = 16
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0 ..< height {
            for column in 0 ..< width {
                let index = (row * width + column) * 4
                let isAccent = row >= height * 7 / 8
                let color = isAccent ? accent : (UInt8(140), UInt8(140), UInt8(140))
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

    private func image(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: data.count, by: 4) {
            data[index] = red
            data[index + 1] = green
            data[index + 2] = blue
        }
        let provider = CGDataProvider(data: Data(data) as CFData)!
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
        )!
    }

    // MARK: - 彩色封面 → 有主色

    func testRedCoverProducesReadableRedAccent() throws {
        let accent = try XCTUnwrap(ArtworkAccentExtractor.accent(from: buffer(red: 220, green: 40, blue: 40)))
        XCTAssertGreaterThan(accent.red, accent.green + 0.3, "红色封面应取到红色主色")
        XCTAssertGreaterThan(accent.red, accent.blue + 0.3)

        let hsv = ArtworkAccentExtractor.hsv(red: accent.red, green: accent.green, blue: accent.blue)
        XCTAssertTrue(
            ArtworkAccentExtractor.outputSaturationRange.contains(hsv.saturation),
            "输出彩度应归一到可读区间，实际 \(hsv.saturation)"
        )
        XCTAssertTrue(
            ArtworkAccentExtractor.outputBrightnessRange.contains(hsv.value),
            "输出明度应归一到可读区间，实际 \(hsv.value)"
        )
    }

    func testDarkBlueCoverIsBrightenedIntoReadableRange() throws {
        let accent = try XCTUnwrap(ArtworkAccentExtractor.accent(from: buffer(red: 20, green: 30, blue: 90)))
        let hsv = ArtworkAccentExtractor.hsv(red: accent.red, green: accent.green, blue: accent.blue)
        XCTAssertGreaterThan(accent.blue, accent.red, "深蓝封面主色应仍是蓝色")
        XCTAssertGreaterThanOrEqual(hsv.value, ArtworkAccentExtractor.outputBrightnessRange.lowerBound)
    }

    func testLowShareColorOnGrayStillWins() throws {
        let accent = try XCTUnwrap(ArtworkAccentExtractor.accent(
            from: mostlyGrayBuffer(accent: (40, 90, 220))
        ))
        XCTAssertGreaterThan(accent.blue, accent.red + 0.2, "灰底上的彩色块应是主色（蓝）")
    }

    // MARK: - 灰白黑 → 回落 nil

    func testNeutralCoversReturnNil() {
        XCTAssertNil(ArtworkAccentExtractor.accent(from: buffer(red: 128, green: 128, blue: 128)), "中灰封面应回落")
        XCTAssertNil(ArtworkAccentExtractor.accent(from: buffer(red: 250, green: 250, blue: 250)), "近白封面应回落")
        XCTAssertNil(ArtworkAccentExtractor.accent(from: buffer(red: 0, green: 0, blue: 0)), "纯黑封面应回落")
    }

    func testFullyTransparentCoverReturnsNil() {
        XCTAssertNil(ArtworkAccentExtractor.accent(from: buffer(red: 220, green: 40, blue: 40, alpha: 0)))
    }

    func testEmptyBufferReturnsNil() {
        let empty = ArtworkAccentExtractor.PixelBuffer(pixels: [], width: 0, height: 0, bytesPerRow: 0)
        XCTAssertNil(ArtworkAccentExtractor.accent(from: empty))
    }

    // MARK: - 图像降采样

    func testDownsampleCapsLongestSideAndKeepsColor() throws {
        let source = image(width: 200, height: 100, red: 220, green: 40, blue: 40)
        let buffer = try XCTUnwrap(ArtworkAccentExtractor.downsample(source))
        XCTAssertLessThanOrEqual(max(buffer.width, buffer.height), ArtworkAccentExtractor.maximumDimension)
        XCTAssertEqual(buffer.width, 64)
        XCTAssertEqual(buffer.height, 32)
        XCTAssertEqual(buffer.pixels[3], 255, "不透明封面 alpha 应为 255")

        let accent = try XCTUnwrap(ArtworkAccentExtractor.accent(from: source))
        XCTAssertGreaterThan(accent.red, accent.green)
    }

    func testSmallImageIsNotUpscaled() throws {
        let source = image(width: 8, height: 8, red: 40, green: 200, blue: 80)
        let buffer = try XCTUnwrap(ArtworkAccentExtractor.downsample(source))
        XCTAssertEqual(buffer.width, 8)
        XCTAssertEqual(buffer.height, 8)
    }

    // MARK: - 缓存（同一封面只算一次 / LRU 上限）

    func testCacheDistinguishesCachedNilFromMiss() {
        let cache = ArtworkAccentCache()
        cache.removeAll()
        XCTAssertFalse(cache.contains("missing"))
        cache.store(nil, forKey: "gray")
        XCTAssertTrue(cache.contains("gray"), "不达标的封面也要缓存，避免反复计算")
        XCTAssertNil(cache.value(forKey: "gray"))
    }

    func testCacheEvictsOldestBeyondCapacity() {
        let cache = ArtworkAccentCache()
        cache.removeAll()
        for index in 0 ..< (ArtworkAccentCache.capacity + 2) {
            cache.store(ArtworkAccentColor(red: 1, green: 0, blue: 0), forKey: "key-\(index)")
        }
        XCTAssertEqual(cache.count, ArtworkAccentCache.capacity)
        XCTAssertFalse(cache.contains("key-0"), "最旧的条目应被淘汰")
        XCTAssertFalse(cache.contains("key-1"))
        XCTAssertTrue(cache.contains("key-2"))
    }

    func testCacheHitRefreshesLRUOrder() {
        let cache = ArtworkAccentCache()
        cache.removeAll()
        cache.store(ArtworkAccentColor(red: 1, green: 0, blue: 0), forKey: "a")
        cache.store(ArtworkAccentColor(red: 0, green: 1, blue: 0), forKey: "b")
        _ = cache.value(forKey: "a")
        XCTAssertEqual(cache.orderedKeys, ["b", "a"], "命中应把条目移到最新端")
    }

    func testCacheKeyIsStableAndContentSensitive() {
        let first = buffer(red: 220, green: 40, blue: 40)
        let same = buffer(red: 220, green: 40, blue: 40)
        let different = buffer(red: 40, green: 220, blue: 40)
        XCTAssertEqual(
            ArtworkAccentExtractor.cacheKey(for: first),
            ArtworkAccentExtractor.cacheKey(for: same)
        )
        XCTAssertNotEqual(
            ArtworkAccentExtractor.cacheKey(for: first),
            ArtworkAccentExtractor.cacheKey(for: different)
        )
    }
}
