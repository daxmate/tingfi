//
//  ArtworkCacheLimitTests.swift
//  TingFiTests
//
//  封面内存缓存上限回归锁（2026-12-07）：真机取证（xhome）显示干净实例稳态
//  99–118MB，其中 ArtworkManager 两处 NSCache 的上限之和本身就是 70MB
//  （memoryCache 40MB + thumbnailCache 30MB）——上限是硬保留量，上限不降稳态
//  就不会降。本批把上限降到 24MB + 12MB = 36MB，并用 fail-closed 用例锁住：
//   ① 四个常量精确等于下调后的值（改数值必须变红）；
//   ② 两处 cost 上限之和 ≤ 40MB（防未来回涨到 70MB 量级）；
//   ③ 每个 cost 上限 ≥ 8MB（防调得过小导致频繁解码）；
//   ④ 共享实例的两个 NSCache 真的采用了这些上限（防常量改了 init 忘了引用）。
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
        #expect(ArtworkManager.memoryCacheCostLimit == 24 * Self.megabyte)
        #expect(ArtworkManager.thumbnailCacheCostLimit == 12 * Self.megabyte)
        #expect(ArtworkManager.memoryCacheCountLimit == 150)
        #expect(ArtworkManager.thumbnailCacheCountLimit == 400)
    }

    @Test("两处 cost 上限之和 ≤ 40MB（防回涨）")
    func combinedCostLimitStaysWithin40MB() {
        let combined = ArtworkManager.memoryCacheCostLimit + ArtworkManager.thumbnailCacheCostLimit
        #expect(combined <= 40 * Self.megabyte)
    }

    @Test("每个 cost 上限 ≥ 8MB（防过小导致频繁解码）")
    func eachCostLimitIsNotTooSmall() {
        #expect(ArtworkManager.memoryCacheCostLimit >= 8 * Self.megabyte)
        #expect(ArtworkManager.thumbnailCacheCostLimit >= 8 * Self.megabyte)
    }

    @Test("共享实例的两个 NSCache 采用上述上限")
    func sharedInstanceAdoptsLimits() {
        let manager = ArtworkManager.shared
        #expect(manager.memoryCache.totalCostLimit == ArtworkManager.memoryCacheCostLimit)
        #expect(manager.thumbnailCache.totalCostLimit == ArtworkManager.thumbnailCacheCostLimit)
        #expect(manager.memoryCache.countLimit == ArtworkManager.memoryCacheCountLimit)
        #expect(manager.thumbnailCache.countLimit == ArtworkManager.thumbnailCacheCountLimit)
    }
}
