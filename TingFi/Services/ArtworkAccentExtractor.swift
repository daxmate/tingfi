//
//  ArtworkAccentExtractor.swift
//  TingFi
//
//  封面主色 → 强调色（T11，2026-12-11）：纯算法 + 按封面缓存的 LRU（iOS + macOS 共用）。
//
//  为什么要「先降采样再统计」：全尺寸封面（≤2048²）逐像素统计在切歌时会把主线程 /
//  CPU 白烧一遍；降采样到 ≤64×64（4096 像素）后再算，结果对用户完全等价。
//
//  为什么要质量门槛：浅灰 / 纯白 / 纯黑的封面算出来的「主色」会让强调色变成不可读的
//  低对比灰，必须回落到现有手动主题色（调用方语义：nil = 用默认色）。
//
//  本文件只依赖 Foundation + CoreGraphics：输入像素缓冲 / CGImage，输出数值颜色（nil = 不达标），
//  不碰文件系统、不碰平台图像类型 ⇒ 可脱离模拟器直编单测（见 TingFiMacTests/ArtworkAccentTests.swift）。
//

import CoreGraphics
import Foundation
import os

/// 强调色候选（sRGB，分量 0...1）。
/// 用普通数值而不是 `Color`：算法层可跨线程、可比较、可断言，颜色类型转换留给调用方。
struct ArtworkAccentColor: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
}

/// 封面取色的纯算法。
enum ArtworkAccentExtractor {
    /// 降采样后的像素缓冲（RGBA8，行优先，alpha 预乘）。
    struct PixelBuffer: Equatable, Sendable {
        var pixels: [UInt8]
        var width: Int
        var height: Int
        var bytesPerRow: Int
    }

    // MARK: - 阈值（口径集中在这一处，单测按这些常量断言）

    /// 降采样目标：最长边 ≤64（64×64 = 4096 个采样点，足够稳定且极快）。
    static let maximumDimension = 64
    /// 至少要有这么多「有彩度」像素才认为封面有可用主色。
    static let minimumSaturatedPixels = 12
    /// 有彩度像素占不透明像素的最低比例（近黑白 / 大面积灰底的封面 → nil）。
    static let minimumSaturatedRatio = 0.08
    /// 单像素彩度下限（低于它算「灰」，不参与主色统计）。
    static let pixelSaturationFloor = 0.16
    /// 单像素明度范围（近黑 / 近白不参与统计）。
    static let pixelBrightnessRange: ClosedRange<Double> = 0.12 ... 0.98
    /// 输出归一化区间：保证强调色在深色 / 浅色主题下都可读（不过灰、不刺白）。
    static let outputSaturationRange: ClosedRange<Double> = 0.55 ... 0.92
    static let outputBrightnessRange: ClosedRange<Double> = 0.68 ... 0.92
    /// 色相直方图：24 个色相桶 × 3 个彩度带（桶内做加权平均，抗噪）。
    static let hueBucketCount = 24
    static let saturationBandCount = 3

    // MARK: - CGImage → 像素（降采样）

    /// 等比缩小到最长边 ≤ `maximumDimension`，画出 RGBA8 像素。
    /// 失败（零尺寸 / 建不出 context）返回 nil。
    static func downsample(_ image: CGImage, maximumDimension: Int = maximumDimension) -> PixelBuffer? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, maximumDimension > 0 else { return nil }

        let longest = max(width, height)
        let scale = longest > maximumDimension ? Double(maximumDimension) / Double(longest) : 1
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(height) * scale).rounded()))
        let bytesPerRow = targetWidth * 4

        var pixels = [UInt8](repeating: 0, count: bytesPerRow * targetHeight)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            return true
        }
        guard drawn else { return nil }
        return PixelBuffer(pixels: pixels, width: targetWidth, height: targetHeight, bytesPerRow: bytesPerRow)
    }

    // MARK: - 对外入口（带缓存）

    /// 取封面强调色（图像版）：降采样后走 `cachedAccent(for:)`。
    /// 主线程只做降采样（64×64，微秒级），统计在调用方后台 task 里跑。
    static func accent(from image: CGImage) -> ArtworkAccentColor? {
        guard let buffer = downsample(image) else { return nil }
        return cachedAccent(for: buffer)
    }

    /// 取像素缓冲的强调色：先查按封面内容哈希的 LRU（同一封面只算一次），未命中再算并写入。
    /// 返回 nil = 主色不达标（调用方回落手动主题色）；nil 也缓存（灰白黑封面不用反复算）。
    /// 线程安全（缓存内部用 `OSAllocatedUnfairLock`），可直接在后台 task 调用。
    static func cachedAccent(for buffer: PixelBuffer) -> ArtworkAccentColor? {
        let key = cacheKey(for: buffer)
        let cache = ArtworkAccentCache.shared
        if cache.contains(key) { return cache.value(forKey: key) }
        let color = accent(from: buffer)
        cache.store(color, forKey: key)
        return color
    }

    // MARK: - 纯算法

    /// 像素缓冲 → 强调色（nil = 封面没有可用的彩色主色）。
    ///
    /// 步骤：跳过透明 / 近黑 / 近白 / 低彩度像素 → 按「色相 × 彩度」加权直方图选出最大桶
    /// → 桶内加权平均色相 / 彩度 / 明度 → 归一到可读区间。
    static func accent(from buffer: PixelBuffer) -> ArtworkAccentColor? {
        guard buffer.width > 0, buffer.height > 0, buffer.bytesPerRow >= buffer.width * 4 else { return nil }

        var opaquePixels = 0
        var saturatedPixels = 0
        var buckets = [Bucket](repeating: Bucket(), count: hueBucketCount * saturationBandCount)

        for row in 0 ..< buffer.height {
            let rowStart = row * buffer.bytesPerRow
            for column in 0 ..< buffer.width {
                let index = rowStart + column * 4
                guard index + 3 < buffer.pixels.count else { continue }
                let alpha = Double(buffer.pixels[index + 3]) / 255
                guard alpha >= 0.5 else { continue }
                opaquePixels += 1

                let hsv = hsv(
                    red: Double(buffer.pixels[index]) / 255,
                    green: Double(buffer.pixels[index + 1]) / 255,
                    blue: Double(buffer.pixels[index + 2]) / 255
                )
                guard hsv.saturation >= pixelSaturationFloor,
                      pixelBrightnessRange.contains(hsv.value) else { continue }
                saturatedPixels += 1

                let hueIndex = min(hueBucketCount - 1, Int(hsv.hue * Double(hueBucketCount)))
                let saturationIndex = min(
                    saturationBandCount - 1,
                    Int((hsv.saturation - pixelSaturationFloor) / (1 - pixelSaturationFloor) * Double(saturationBandCount))
                )
                // 彩度 × 明度作权重：鲜艳的中亮色主导，暗部 / 灰部只是陪衬。
                buckets[hueIndex * saturationBandCount + saturationIndex].add(hsv, weight: hsv.saturation * hsv.value)
            }
        }

        guard opaquePixels >= minimumSaturatedPixels, saturatedPixels >= minimumSaturatedPixels,
              Double(saturatedPixels) / Double(opaquePixels) >= minimumSaturatedRatio else { return nil }
        guard let best = buckets.max(by: { $0.weight < $1.weight }), best.weight > 0 else { return nil }

        // 桶宽 15°，桶内色相不会跨 0/1 ⇒ 圆形平均后直接归一。
        let rawHue = atan2(best.sinSum, best.cosSum) / (2 * Double.pi)
        let hue = rawHue < 0 ? rawHue + 1 : rawHue
        let saturation = clamp(best.saturationSum / best.weight, to: outputSaturationRange)
        let value = clamp(best.valueSum / best.weight, to: outputBrightnessRange)
        return rgb(hue: hue, saturation: saturation, value: value)
    }

    /// 封面内容哈希（降采样缓冲的 FNV-1a + 尺寸）：同一封面 → 同一键，跨设备 / 跨启动稳定。
    static func cacheKey(for buffer: PixelBuffer) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in buffer.pixels {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return "\(buffer.width)x\(buffer.height):\(String(hash, radix: 16))"
    }

    // MARK: - 色彩空间工具

    struct HSV: Equatable, Sendable {
        var hue: Double
        var saturation: Double
        var value: Double
    }

    /// RGB（0...1）→ HSV（hue 0...1）。
    static func hsv(red: Double, green: Double, blue: Double) -> HSV {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        var hue = 0.0
        if delta > 0 {
            if maximum == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        let saturation = maximum == 0 ? 0 : delta / maximum
        return HSV(hue: hue, saturation: saturation, value: maximum)
    }

    /// HSV（hue 0...1）→ RGB（0...1）。
    static func rgb(hue: Double, saturation: Double, value: Double) -> ArtworkAccentColor {
        let sector = (hue - hue.rounded(.down)) * 6
        let chroma = value * saturation
        let secondary = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let match = value - chroma
        let (red, green, blue): (Double, Double, Double) = switch Int(sector) {
        case 0: (chroma, secondary, 0)
        case 1: (secondary, chroma, 0)
        case 2: (0, chroma, secondary)
        case 3: (0, secondary, chroma)
        case 4: (secondary, 0, chroma)
        default: (chroma, 0, secondary)
        }
        return ArtworkAccentColor(red: red + match, green: green + match, blue: blue + match)
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    /// 直方图桶：加权和（色相用 sin/cos 做圆形平均）。
    private struct Bucket {
        var weight = 0.0
        var sinSum = 0.0
        var cosSum = 0.0
        var saturationSum = 0.0
        var valueSum = 0.0

        mutating func add(_ hsv: HSV, weight: Double) {
            self.weight += weight
            sinSum += sin(2 * Double.pi * hsv.hue) * weight
            cosSum += cos(2 * Double.pi * hsv.hue) * weight
            saturationSum += hsv.saturation * weight
            valueSum += hsv.value * weight
        }
    }
}

/// 封面 → 强调色的 LRU（上限 64；同图只算一次）。线程安全：取色在后台 task 里跑。
///
/// `value(forKey:)` 返回 nil 既可能「没缓存」也可能「缓存了 nil（不达标）」，
/// 调用方先 `contains(_:)` 区分（这是刻意设计：灰白黑封面也要缓存，避免反复算）。
final class ArtworkAccentCache: Sendable {
    static let shared = ArtworkAccentCache()

    /// 缓存上限（64 张封面 × 一个三元组，内存可忽略）。
    static let capacity = 64

    /// 一条缓存记录：单独包一层是为了把「缓存了 nil」与「没有这条」区分开。
    private struct Entry: Sendable {
        let color: ArtworkAccentColor?
    }

    /// 受锁保护的全部可变状态。`OSAllocatedUnfairLock` 让类型本身真的 Sendable，
    /// 不需要 `@unchecked Sendable`（并发注解棘轮只降不升）。
    private struct State: Sendable {
        var storage: [String: Entry] = [:]
        var order: [String] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func contains(_ key: String) -> Bool {
        state.withLock { $0.storage[key] != nil }
    }

    func value(forKey key: String) -> ArtworkAccentColor? {
        state.withLock { locked in
            guard let entry = locked.storage[key] else { return nil }
            Self.touch(key, in: &locked)
            return entry.color
        }
    }

    func store(_ color: ArtworkAccentColor?, forKey key: String) {
        state.withLock { locked in
            locked.storage[key] = Entry(color: color)
            Self.touch(key, in: &locked)
            while locked.order.count > Self.capacity, let oldest = locked.order.first {
                locked.order.removeFirst()
                locked.storage.removeValue(forKey: oldest)
            }
        }
    }

    /// 缓存条数（测试用）。
    var count: Int {
        state.withLock { $0.storage.count }
    }

    /// 当前 LRU 顺序（最旧 → 最新，测试用）。
    var orderedKeys: [String] {
        state.withLock { $0.order }
    }

    func removeAll() {
        state.withLock { locked in
            locked.storage.removeAll()
            locked.order.removeAll()
        }
    }

    private static func touch(_ key: String, in state: inout State) {
        state.order.removeAll { $0 == key }
        state.order.append(key)
    }
}
