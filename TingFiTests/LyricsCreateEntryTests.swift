//
//  LyricsCreateEntryTests.swift
//  TingFiTests
//
//  「自制歌词」入口可见判据（LyricsCreateEntry）纯逻辑测试：
//  - 歌词搜索页常驻入口：只要宿主提供回调就显示（有手动歌词时同样是编辑 / 替换入口）
//  - 空态入口：仅「无歌词」态 + 宿主提供回调时显示；纯音乐 / 加载中不给入口
//

import Foundation
import Testing

@testable import TingFi

@Suite("自制歌词入口可见判据")
struct LyricsCreateEntryTests {
    @Test("搜索页常驻入口：宿主提供回调即显示，与手动歌词状态无关")
    func searchPageEntryFollowsHandler() {
        #expect(LyricsCreateEntry.showsSearchPageEntry(hasHandler: true))
        #expect(!LyricsCreateEntry.showsSearchPageEntry(hasHandler: false))
    }

    @Test("空态入口：仅无歌词态且有回调时显示")
    func emptyStateEntryRequiresNotFoundAndHandler() {
        #expect(LyricsCreateEntry.showsEmptyStateEntry(isNotFound: true, hasHandler: true))
        #expect(!LyricsCreateEntry.showsEmptyStateEntry(isNotFound: true, hasHandler: false))
        #expect(!LyricsCreateEntry.showsEmptyStateEntry(isNotFound: false, hasHandler: true))
        #expect(!LyricsCreateEntry.showsEmptyStateEntry(isNotFound: false, hasHandler: false))
    }
}
