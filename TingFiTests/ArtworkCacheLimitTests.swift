//
//  ArtworkCacheLimitTests.swift
//  TingFiTests
//
//  封面内存缓存与解码尺寸上限回归锁（2026-12-07）：真机取证（xhome Release，带栈实例
//  归因）显示 `DefaultPurgeableMallocZone` 里 9 块共 20.5MB 全是 4112KB（1024²×4 + 块头）
//  的全尺寸封面位图，切歌时 CG raster 涨约 4MB、footprint 台阶式上涨 139 → 167 → 199MB。
//  本批把上限降到 8MB + 6MB，并把全尺寸解码尺寸降到 768px，用 fail-closed 用例锁住：
//   ① 四个常量精确等于下调后的值（改数值必须变红）；
//   ② 两处 cost 上限之和 ≤ 40MB（防未来回涨到 70MB 量级）；
//   ③ 每个 cost 上限 ≥ 6MB（防调得过小导致频繁解码）；
//   ④ 共享实例的两个 NSCache 真的采用了这些上限（防常量改了 init 忘了引用）；
//   ⑤ 全尺寸解码上限 == 768（只降 NSCache 上限不降解码尺寸，内存台阶砍不掉）。
//
//  构造说明：`ArtworkManager.shared` 是生产单例，init 会建目录 / 读映射 / 注册
//  通知观察者；同进程内只会执行一次，且既有测试（ArtworkCacheCostTests）已在用，
//  故此处直接读实例属性，视为安全。
//

import Foundation
import Testing
@testable import TingFi

@Suite("封面内存缓存上限")
@MainActor
struct ArtworkCacheLimitTests {
    private static let megabyte = 1024 * 1024

    @Test("四个上限常量精确等于 2026-12-07 下调后的值")
    func constantsMatchLoweredBaseline() {
        #expect(ArtworkManager.memoryCacheCostLimit == 8 * Self.megabyte)
        #expect(ArtworkManager.thumbnailCacheCostLimit == 6 * Self.megabyte)
        #expect(ArtworkManager.memoryCacheCountLimit == 24)
        #expect(ArtworkManager.thumbnailCacheCountLimit == 200)
    }

    @Test("两处 cost 上限之和 ≤ 40MB（防回涨）")
    func combinedCostLimitStaysWithin40MB() {
        let combined = ArtworkManager.memoryCacheCostLimit + ArtworkManager.thumbnailCacheCostLimit
        #expect(combined <= 40 * Self.megabyte)
    }

    @Test("每个 cost 上限 ≥ 6MB（防过小导致频繁解码）")
    func eachCostLimitIsNotTooSmall() {
        #expect(ArtworkManager.memoryCacheCostLimit >= 8 * Self.megabyte)
        #expect(ArtworkManager.thumbnailCacheCostLimit >= 6 * Self.megabyte)
    }

    @Test("共享实例的两个 NSCache 采用上述上限")
    func sharedInstanceAdoptsLimits() {
        let manager = ArtworkManager.shared
        #expect(manager.memoryCache.totalCostLimit == ArtworkManager.memoryCacheCostLimit)
        #expect(manager.thumbnailCache.totalCostLimit == ArtworkManager.thumbnailCacheCostLimit)
        #expect(manager.memoryCache.countLimit == ArtworkManager.memoryCacheCountLimit)
        #expect(manager.thumbnailCache.countLimit == ArtworkManager.thumbnailCacheCountLimit)
    }

    @Test("全尺寸解码上限降到 768px（播放页 360pt × 2x ≈ 720px）")
    func fullArtworkPixelCeilingIsReduced() {
        #expect(ArtworkManager.maxFullArtworkPixelSize == 768)
    }
}
