//
//  MacWindowGlassFallbackTests.swift
//  TingFiMacTests
//
//  整窗毛玻璃空态 logo 兜底的纯逻辑测试（2026-12-22）：
//  - 取图选择顺序：current → idle → nil（nil 由 MacWindowGlass 走默认 logo 兜底）；
//  - 默认兜底缓存 key 稳定、忽略旧曲目 key、与曲目 key 不冲突。
//

import XCTest

final class MacWindowGlassFallbackTests: XCTestCase {
    private func makeTrack(_ stableId: String) -> Track {
        Track(stableId: stableId, title: stableId, path: "/tmp/\(stableId).flac")
    }

    func testSelectionOrderCurrentThenIdleThenDefaultLogo() {
        let current = makeTrack("current")
        let idle = makeTrack("idle")

        let currentSelection = MacWindowGlassArtwork.select(currentTrack: current, idleTrack: idle)
        XCTAssertEqual(currentSelection?.track.stableId, "current")
        XCTAssertEqual(currentSelection?.source, .current)

        let idleSelection = MacWindowGlassArtwork.select(currentTrack: nil, idleTrack: idle)
        XCTAssertEqual(idleSelection?.track.stableId, "idle")
        XCTAssertEqual(idleSelection?.source, .idle)

        let noSelection = MacWindowGlassArtwork.select(currentTrack: nil, idleTrack: nil)
        XCTAssertNil(noSelection)
        // 无曲目 = 无封面 → MacWindowGlass 走默认 logo 兜底（hasArtwork 判定恒 true）
        XCTAssertTrue(MacWindowGlassDefaultArtwork.usesDefaultLogo(hasArtwork: noSelection != nil))
        XCTAssertEqual(
            MacWindowGlassDefaultArtwork.effectiveCacheKey(hasArtwork: noSelection != nil, trackKey: nil),
            MacWindowGlassDefaultArtwork.cacheKey
        )
    }

    func testDefaultCacheKeyIsStableAndDoesNotCollideWithTrackKey() {
        XCTAssertEqual(MacWindowGlassDefaultArtwork.cacheKey, "app-logo-default-v1")

        let trackKey = "track-stable-123"
        XCTAssertNotEqual(MacWindowGlassDefaultArtwork.cacheKey, trackKey)
        // 有封面（非 nil 判定）沿用曲目 key，不被默认 key 顶替
        XCTAssertEqual(
            MacWindowGlassDefaultArtwork.effectiveCacheKey(hasArtwork: true, trackKey: trackKey),
            trackKey
        )
        XCTAssertFalse(MacWindowGlassDefaultArtwork.usesDefaultLogo(hasArtwork: true))
        // 无封面时固定用默认 key，忽略调用方残留的旧曲目 key（避免污染曲目缓存）
        XCTAssertEqual(
            MacWindowGlassDefaultArtwork.effectiveCacheKey(hasArtwork: false, trackKey: trackKey),
            MacWindowGlassDefaultArtwork.cacheKey
        )
        XCTAssertEqual(
            MacWindowGlassDefaultArtwork.effectiveCacheKey(hasArtwork: false, trackKey: nil),
            MacWindowGlassDefaultArtwork.cacheKey
        )
        XCTAssertNil(MacWindowGlassDefaultArtwork.effectiveCacheKey(hasArtwork: true, trackKey: nil))
    }
}
