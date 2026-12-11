//
//  GuideCatalogTests.swift
//  TingFiTests
//
//  帮助中心目录（GuideCatalog）一致性：
//  - 条目 id 唯一 / 非空；每节至少 1 条；总数锁定为现有清单条目数
//  - 每条 titleKey / detailKey（含分组标题）在 8 个 lproj 都能解析出非空文案
//  - 每个 icon 非空；可演示条目与 .none 静态条目都存在
//
//  口径说明：P0 内联清单 14 条（player 3 + lyrics 5 + controls 1 + smart 2 + misc 3）；
//  P2b 新增 sync 分组 2 条（sync_pairing / sync_result）⇒ 16 条 / 6 分组。
//  2026-12-11 用户拍板把「退出跟唱」合并进「双击开启跟唱」⇒ 15 条 / 6 分组。
//  若清单有意增减，改 GuideCatalog 的同时必须显式改这里。
//
//  演示类型：每个 GuideDemoKind（除 .none）都必须至少被一条条目使用——
//  否则新增 kind 后忘了接线，详情页会落回静态说明而不报错。
//

import Foundation
import Testing

@testable import TingFi

@Suite("GuideCatalog 帮助目录")
struct GuideCatalogTests {
    private static let languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "ru"]

    @Test("条目 id 唯一且非空")
    func idsAreUnique() {
        let entries = GuideCatalog.allEntries
        #expect(!entries.isEmpty)

        for entry in entries {
            #expect(!entry.id.isEmpty, "存在空 id")
        }

        let ids = entries.map(\.id)
        #expect(Set(ids).count == ids.count, "重复 id：\(ids)")
    }

    @Test("每节至少 1 条，且总数锁定 15 / 6 分组")
    func sectionCoverage() {
        for section in GuideCatalog.sections {
            #expect(!section.entries.isEmpty, "空分组：\(section.id.rawValue)")
        }

        let covered = Set(GuideCatalog.sections.map(\.id))
        #expect(covered == Set(GuideSectionID.allCases), "有分组没有出现在目录里")
        // 2026-12-11 用户拍板：把「退出跟唱」合并进「双击开启跟唱」（同一条目讲开启/退出），16 → 15。
        #expect(GuideCatalog.allEntries.count == 15, "条目数变化：\(GuideCatalog.allEntries.count)")
        #expect(GuideCatalog.sections.count == 6, "分组数变化：\(GuideCatalog.sections.count)")
    }

    @Test("每个演示类型（除 .none）至少被一条条目使用")
    func everyDemoKindIsUsed() {
        let used = Set(GuideCatalog.allEntries.map(\.demo))

        for kind in GuideDemoKind.allCases where kind != .none {
            #expect(used.contains(kind), "演示类型没有任何条目使用：\(kind)")
        }
    }

    @Test("歌词两条入口分别使用「进入全屏歌词」/「歌词搜索」演示")
    func lyricsDemoKindsMatchRealGestures() {
        let byID = Dictionary(GuideCatalog.allEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 进入全屏歌词 = 小歌词窗单击 / 播放页左滑；歌词搜索 = 播放页右滑（唯一实现见 PlayerView+PageGestures）
        #expect(byID["open_full_lyrics"]?.demo == .openFullLyrics)
        #expect(byID["search_lyrics"]?.demo == .searchLyrics)
    }

    @Test("跟唱两条分别使用「双击开启（含退出）」/「模式内操作」演示")
    func karaokeDemoKindsMatchRealGestures() {
        let byID = Dictionary(GuideCatalog.allEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 2026-12-11 用户拍板：退出与开启合并为一条（分镜天然演到控制条收回），只剩两条。
        #expect(byID["karaoke_start"]?.demo == .karaokeEnter)
        #expect(byID["karaoke_controls"]?.demo == .karaokeControls)
        #expect(byID["karaoke_exit"] == nil, "退出跟唱应已合并，不再单列条目")
    }

    @Test("titleKey / detailKey 在 8 个语言都有非空文案")
    func localizedCopyExistsInAllLanguages() {
        for entry in GuideCatalog.allEntries {
            for key in [entry.titleKey, entry.detailKey] {
                for language in Self.languages {
                    let value = AppLanguageResources.localizedString(forKey: key, languageCode: language)
                    #expect(value?.isEmpty == false, "缺少文案：key=\(key) language=\(language)")
                }
            }
        }
    }

    @Test("分组标题在 8 个语言都有非空文案")
    func sectionTitlesExistInAllLanguages() {
        for section in GuideCatalog.sections {
            for language in Self.languages {
                let value = AppLanguageResources.localizedString(forKey: section.titleKey, languageCode: language)
                #expect(
                    value?.isEmpty == false,
                    "缺少分组标题：key=\(section.titleKey) language=\(language)"
                )
            }
        }
    }

    @Test("icon 非空；可演示条目与静态条目都存在")
    func iconsAndDemos() {
        for entry in GuideCatalog.allEntries {
            #expect(!entry.icon.isEmpty, "空 icon：\(entry.id)")
        }

        #expect(GuideCatalog.allEntries.contains { $0.demo != .none }, "没有任何可演示条目")
        // 2026-12-10：全部条目都接上了演示（含设置/库/同步六段），不再要求存在 .none 静态条目；
        // .none 的静态说明分支仍保留在 GuideDemoView，供以后新增条目兜底。
        #expect(GuideCatalog.allEntries.allSatisfy { $0.demo != .none }, "有条目没有接上演示")
    }
}
