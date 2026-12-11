//
//  MacTestSupport.swift
//  TingFiMacTests
//
//  共享夹具：独立 UserDefaults suite、Track 构造、本地化替身。
//  不复制任何生产实现——Track / UserDefaults 语义一律来自生产源码。
//

import AppKit
import Foundation
import XCTest

enum MacTestSupport {
    /// 每个用例独立 suite：互不污染，也不会写进本机 TingFi 的真实偏好。
    static func freshDefaults(_ name: String) -> UserDefaults {
        let suite = "com.daxmate.tingfi.mac-tests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("无法创建 UserDefaults suite：\(suite)")
        }
        // suite 可能残留旧值：清空后再用（首次创建时这一步是空操作）。
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    /// 测试夹具窗口**不得上屏**：跑 macOS 单测时桌面不应出现白色矩形。
    ///
    /// 为什么用 alpha=0 而不是「不 orderFront」：夹具要的是真实窗口行为 ——
    /// `scrollView.scrollerStyle` 的系统解析、工具栏/侧栏玻璃层级、真实 setFrame 生效
    /// 都要求窗口真的挂到屏幕（window.screen / backing scale）上；直接不 orderFront
    /// 或 orderOut 会让这些行为退化成离屏值。alpha=0 时窗口仍在 window server 里、
    /// 布局与坐标完全真实，只是**完全透明**，用户看不到。
    ///
    /// - hasShadow：透明窗口仍可能投下阴影，关掉。
    /// - isReleasedWhenClosed：夹具窗口生命周期归测试持有，避免关窗后悬垂指针。
    static func hideFromScreen(_ window: NSWindow) {
        window.alphaValue = 0
        window.hasShadow = false
        window.isReleasedWhenClosed = false
    }

    /// 最小可用 Track（纯值；测试不落库）。
    static func makeTrack(
        stableId: String = "stable-1",
        title: String = "Song",
        artistId: Int64? = nil,
        path: String = "/music/song.m4a"
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: artistId,
            title: title,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            replaygainSource: nil,
            replaygainAnalysisState: nil,
            replaygainAnalyzedAt: nil,
            replaygainAlbumAnalysisAt: nil,
            isOffline: nil
        )
    }
}
