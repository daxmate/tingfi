//
//  PlaybackFormatCapabilityTests.swift
//  TingFiMacTests
//
//  T6 格式能力判定单测（生产源随测试包编译：TingFi/Models/PlaybackFormatCapability.swift）。
//  锁定：不可淡化格式集合、大小写不敏感、native 格式不受限、macOS 上 SFB 同格式仍可无缝。
//

import XCTest

final class PlaybackFormatCapabilityTests: XCTestCase {
    func testCrossfadeUnsupportedFormats() {
        for ext in ["ogg", "opus", "ape", "dsf", "dff", "OGG", "Opus"] {
            let limitations = PlaybackFormatCapability.limitations(forPathExtension: ext)
            XCTAssertTrue(limitations.crossfadeUnsupported, "\(ext) 应不支持交叉淡化")
            XCTAssertFalse(PlaybackFormatCapability.supportsCrossfade(forPathExtension: ext))
        }
    }

    func testNativeFormatsHaveNoLimitations() {
        for ext in ["mp3", "flac", "m4a", "wav", "aac", ""] {
            let limitations = PlaybackFormatCapability.limitations(forPathExtension: ext)
            XCTAssertTrue(limitations.isEmpty, "\(ext) 不应受限")
            XCTAssertTrue(PlaybackFormatCapability.supportsCrossfade(forPathExtension: ext))
            XCTAssertTrue(PlaybackFormatCapability.supportsSeamlessGapless(forPathExtension: ext))
        }
    }

    func testGaplessLimitIsPlatformAccurate() {
        let limitations = PlaybackFormatCapability.limitations(forPathExtension: "ogg")
        #if os(macOS)
            // macOS 走 SFB 队列：同采样率/声道/布局的相邻曲目仍可无缝（AudioPlayer.mm）。
            XCTAssertFalse(limitations.gaplessUnsupported)
        #else
            XCTAssertTrue(limitations.gaplessUnsupported)
        #endif
    }

    func testPathAndExtensionAgree() {
        XCTAssertEqual(
            PlaybackFormatCapability.limitations(forPath: "/tmp/music/a.FLAC"),
            PlaybackFormatCapability.limitations(forPathExtension: "flac")
        )
        XCTAssertEqual(
            PlaybackFormatCapability.limitations(forPath: "/tmp/music/a.ogg"),
            PlaybackFormatCapability.limitations(forPathExtension: "ogg")
        )
        XCTAssertTrue(PlaybackFormatCapability.limitations(forPath: "/tmp/music/noext").isEmpty)
    }
}
