//
//  ArtworkCacheCostTests.swift
//  TingFiTests
//
//  缩略图缓存 cost 回归锁（2026-12-06）：`ArtworkManager.getThumbnail` 的两处插入
//  此前调 `setObject(_:forKey:)` 不传 cost ⇒ `thumbnailCache.totalCostLimit`（30MB）
//  形同虚设，只有 `countLimit`（600）生效。本文件锁两件事：
//   ① 写入缓存时携带的 cost == 解码后像素字节数（`bytesPerRow × height`）；
//   ② cost 恒 ≥ 1（NSCache 对 cost 0 不记账）。
//
//  为什么不断言「NSCache 超限后淘汰」：淘汰时机是文档明确的「may evict」而非同步契约，
//  写死会在 CI 上偶发假红 ⇒ 改为锁住「插入时携带的 cost」口径（README 同款做法见
//  ArtworkCacheSafetyTests 对 private init 单例的绕法说明）。
//

import Foundation
import Testing
@testable import TingFi
import UIKit

@Suite("封面缩略图缓存 cost")
struct ArtworkCacheCostTests {
    /// 生成指定像素尺寸的位图（scale = 1 ⇒ 点 = 像素，bytesPerRow 可预期）
    private func makeImage(width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: height),
            format: format
        )
        return renderer.image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    @Test("cost = bytesPerRow × height（解码缓冲字节数）")
    func costMatchesDecodedBuffer() throws {
        let image = makeImage(width: 120, height: 80)
        let cg = try #require(image.cgImage)
        #expect(ArtworkManager.decodedByteCost(of: image) == cg.bytesPerRow * cg.height)
        // 下限：像素数 × 4（RGBA8 每像素）
        #expect(ArtworkManager.decodedByteCost(of: image) >= 120 * 80 * 4)
    }

    @Test("写入缓存时携带的 cost 与像素字节数一致")
    func storeCarriesPixelCost() {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 1024 * 1024
        let image = makeImage(width: 64, height: 64)
        let key = "thumb-cost-test" as NSString
        let cost = ArtworkManager.store(image, in: cache, forKey: key)
        #expect(cost == ArtworkManager.decodedByteCost(of: image))
        #expect(cache.object(forKey: key) === image)
    }

    @Test("cost 恒 ≥ 1（cost 0 不占额度）")
    func costNeverZero() {
        let tiny = makeImage(width: 1, height: 1)
        #expect(ArtworkManager.decodedByteCost(of: tiny) >= 1)
    }
}
