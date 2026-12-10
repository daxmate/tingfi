//
//  GuideSearchTests.swift
//  TingFiTests
//
//  帮助中心搜索匹配（GuideSearch 唯一实现）纯逻辑测试：
//  - 空查询 / 纯空白 → 全部命中；标题命中；详情命中
//  - 大小写 / 变音符号不敏感；首尾空白去除；无命中返回 false
//

import Foundation
import Testing

@testable import TingFi
@Suite("帮助中心搜索匹配（GuideSearch）")
struct GuideSearchTests {
    @Test("空查询 / 纯空白 → 全部命中（不过滤）")
    func emptyQueryMatchesAll() {
        #expect(GuideSearch.matches(query: "", title: "横滑封面切歌", detail: "在封面上左右滑动"))
        #expect(GuideSearch.matches(query: "   ", title: "横滑封面切歌", detail: "在封面上左右滑动"))
        #expect(GuideSearch.matches(query: "\n\t", title: "Title", detail: "Detail"))
    }

    @Test("标题命中")
    func titleHit() {
        #expect(GuideSearch.matches(query: "切歌", title: "横滑封面切歌", detail: "左右滑动切换"))
    }

    @Test("详情命中")
    func detailHit() {
        #expect(GuideSearch.matches(query: "均衡器", title: "展开更多控制", detail: "音量、均衡器、播放模式都在里面"))
    }

    @Test("大小写 / 变音符号不敏感")
    func caseAndDiacriticsInsensitive() {
        #expect(GuideSearch.matches(query: "swipe", title: "Swipe the artwork", detail: ""))
        #expect(GuideSearch.matches(query: "SWIPE", title: "swipe the artwork", detail: ""))
        #expect(GuideSearch.matches(query: "cafe", title: "Café", detail: ""))
    }

    @Test("首尾空白不影响匹配")
    func trimsWhitespace() {
        #expect(GuideSearch.matches(query: "  歌词  ", title: "全屏歌词", detail: ""))
    }

    @Test("标题与详情都不含 → 不命中")
    func noMatch() {
        #expect(GuideSearch.matches(query: "均衡器", title: "横滑封面切歌", detail: "左右滑动") == false)
    }
}
