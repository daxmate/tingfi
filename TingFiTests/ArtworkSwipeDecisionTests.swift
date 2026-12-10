//
//  ArtworkSwipeDecisionTests.swift
//  TingFiTests
//
//  封面横滑「提交切歌」判定（生产手势与手势练习场共用的唯一实现）：
//  - 阈值边界：严格大于，相等不算
//  - 快速回甩（预测位移超阈值）也提交
//  - 方向取位移 / 预测中绝对值较大者的符号
//

import CoreGraphics
import Testing

@testable import TingFi

@Suite("ArtworkSwipeDecision 封面横滑提交")
struct ArtworkSwipeDecisionTests {
    @Test("阈值常量与生产手势一致")
    func constants() {
        #expect(ArtworkSwipeDecision.minimumDistance == 8)
        #expect(ArtworkSwipeDecision.distanceRatio == 0.22)
        #expect(ArtworkSwipeDecision.projectionRatio == 0.34)
    }

    @Test("位移恰好等于 22% 宽度不算提交，再多一点才算")
    func distanceBoundary() {
        let width: CGFloat = 300
        #expect(!ArtworkSwipeDecision.shouldCommit(
            translation: width * 0.22,
            projected: 0,
            width: width
        ))
        #expect(ArtworkSwipeDecision.shouldCommit(
            translation: width * 0.22 + 0.5,
            projected: 0,
            width: width
        ))
    }

    @Test("预测位移恰好等于 34% 宽度不算提交（正负一致）")
    func projectionBoundary() {
        let width: CGFloat = 200
        #expect(!ArtworkSwipeDecision.shouldCommit(
            translation: 0,
            projected: width * 0.34,
            width: width
        ))
        #expect(!ArtworkSwipeDecision.shouldCommit(
            translation: 0,
            projected: -width * 0.34,
            width: width
        ))
        #expect(ArtworkSwipeDecision.shouldCommit(
            translation: 0,
            projected: -(width * 0.34 + 0.5),
            width: width
        ))
    }

    @Test("短位移 + 快速回甩也提交")
    func flickCommits() {
        let width: CGFloat = 300
        #expect(ArtworkSwipeDecision.shouldCommit(translation: 5, projected: 120, width: width))
        #expect(ArtworkSwipeDecision.shouldCommit(translation: -10, projected: -110, width: width))
    }

    @Test("小位移且无回甩不提交")
    func smallDragDoesNotCommit() {
        let width: CGFloat = 300
        #expect(!ArtworkSwipeDecision.shouldCommit(translation: 20, projected: 30, width: width))
        #expect(!ArtworkSwipeDecision.shouldCommit(translation: -20, projected: -30, width: width))
    }

    @Test("方向取绝对值较大者的符号")
    func directionPicksLargerMagnitude() {
        #expect(ArtworkSwipeDecision.direction(translation: 40, projected: 20) == .previous)
        #expect(ArtworkSwipeDecision.direction(translation: -40, projected: -20) == .next)
        // 预测压过位移：符号由预测决定
        #expect(ArtworkSwipeDecision.direction(translation: 10, projected: -80) == .next)
        #expect(ArtworkSwipeDecision.direction(translation: -10, projected: 80) == .previous)
    }

    @Test("位移与预测都为 0 时无方向")
    func zeroHasNoDirection() {
        #expect(ArtworkSwipeDecision.direction(translation: 0, projected: 0) == nil)
    }

    @Test("绝对值相等时以位移为准")
    func tieUsesTranslation() {
        #expect(ArtworkSwipeDecision.direction(translation: -30, projected: 30) == .next)
    }
}
