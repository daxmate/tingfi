//
//  HintSystemTests.swift
//  TingFiTests
//
//  首次提示气泡（HintSystem）纯逻辑测试：
//  - 未读 → showIfNeeded 返回 true 并标记已读；再调用返回 false
//  - resetAll 恢复所有提示点
//  - 不同提示点互不影响
//  - 播放页两个锚定提示（封面 / 控制区）各自只出现一次，且「看过封面 → 直接给控制区」
//  注意：HintCoordinator 使用 HintStore.shared（UserDefaults.standard），
//  测试串行执行并在前后清空 hint.seen.* 键，避免相互污染。
//

import Foundation
import Testing

@testable import TingFi
@Suite("HintSystem 首次提示气泡", .serialized)
struct HintSystemTests {
    private func resetAll() {
        HintStore.shared.resetAll()
    }

    @Test("未读 → showIfNeeded 返回 true 并标记；再调用返回 false")
    func unreadThenSeen() {
        resetAll()
        defer { resetAll() }

        #expect(HintStore.shared.hasSeen(.artworkSwipe) == false)
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == true)
        #expect(HintStore.shared.hasSeen(.artworkSwipe) == true)
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == false)
    }

    @Test("resetAll 恢复所有提示点为未读")
    func resetAllRestores() {
        resetAll()
        defer { resetAll() }

        for key in HintKey.allCases {
            #expect(HintCoordinator.showIfNeeded(key) == true)
            #expect(HintStore.shared.hasSeen(key) == true)
        }

        HintStore.shared.resetAll()

        for key in HintKey.allCases {
            #expect(HintStore.shared.hasSeen(key) == false)
        }
    }

    @Test("提示点清单：播放页拆成封面 / 控制区两个锚点，playbackPage 已移除")
    func keyCatalog() {
        let rawValues = Set(HintKey.allCases.map(\.rawValue))
        #expect(rawValues == ["artworkSwipe", "playerControls", "fullLyricsPage", "lyricsSearchPage"])
    }

    @Test("不同提示点互不影响")
    func keysAreIndependent() {
        resetAll()
        defer { resetAll() }

        // 三个提示点首次调用都返回 true（彼此不串扰）
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == true)
        #expect(HintCoordinator.showIfNeeded(.fullLyricsPage) == true)
        #expect(HintCoordinator.showIfNeeded(.lyricsSearchPage) == true)

        // 只看过 artworkSwipe 时，其他 key 仍为未读
        HintStore.shared.resetAll()
        HintStore.shared.markSeen(.artworkSwipe)
        #expect(HintStore.shared.hasSeen(.artworkSwipe) == true)
        #expect(HintStore.shared.hasSeen(.fullLyricsPage) == false)
        #expect(HintStore.shared.hasSeen(.lyricsSearchPage) == false)
        #expect(HintCoordinator.showIfNeeded(.fullLyricsPage) == true)
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == false)
    }

    @Test("播放页两个锚定提示：各自只出现一次；看过封面后直接轮到控制区")
    func playerHintsAreSequentialButIndependent() {
        resetAll()
        defer { resetAll() }

        // 首次：封面先出现，控制区此时仍未读
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == true)
        #expect(HintStore.shared.hasSeen(.playerControls) == false)
        // 关掉封面后轮到控制区
        #expect(HintCoordinator.showIfNeeded(.playerControls) == true)
        // 两者都不会再出现
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == false)
        #expect(HintCoordinator.showIfNeeded(.playerControls) == false)

        // 已看过封面再进播放页：封面跳过，控制区仍按自己的标记独立判断
        HintStore.shared.resetAll()
        HintStore.shared.markSeen(.artworkSwipe)
        #expect(HintCoordinator.showIfNeeded(.artworkSwipe) == false)
        #expect(HintCoordinator.showIfNeeded(.playerControls) == true)
    }
}
