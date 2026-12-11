//
//  RadioDeterminismTests.swift
//  TingFiMacTests
//
//  T13 种子电台：随机源与稳定散列（同 seed 可复现的唯一基础）。
//  生产实现：TingFi/Services/RecommendationSeededRandom.swift（从推荐种子抽样原样搬出）。
//

import Foundation
import XCTest

final class RadioDeterminismTests: XCTestCase {
    func testSeededRandomIsReproducible() {
        var first = RecommendationSeededRandom(seed: 12345)
        var second = RecommendationSeededRandom(seed: 12345)
        for _ in 0 ..< 32 {
            XCTAssertEqual(first.next(), second.next())
        }
    }

    func testDifferentSeedsDiverge() {
        var first = RecommendationSeededRandom(seed: 1)
        var second = RecommendationSeededRandom(seed: 2)
        var differences = 0
        for _ in 0 ..< 32 where first.next() != second.next() {
            differences += 1
        }
        XCTAssertGreaterThan(differences, 20, "不同 seed 的输出应显著不同")
    }

    func testStableHashIsDeterministicAndDiscriminating() {
        XCTAssertEqual(RadioSession.stableHash("seed-track"), RadioSession.stableHash("seed-track"))
        XCTAssertNotEqual(RadioSession.stableHash("seed-track"), RadioSession.stableHash("seed-tracK"))
        XCTAssertNotEqual(RadioSession.stableHash(""), RadioSession.stableHash("a"))
    }
}
