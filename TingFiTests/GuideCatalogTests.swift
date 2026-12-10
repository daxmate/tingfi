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
//  若清单有意增减，改 GuideCatalog 的同时必须显式改这里。
//
//  P2b 追加：页面级帮助入口（GuideContext）的深链必须指向真实存在的条目，
//  否则 sheet 会静默少几行（id 过滤是 compactMap，不会崩）。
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

    @Test("每节至少 1 条，且总数锁定 16 / 6 分组")
    func sectionCoverage() {
        for section in GuideCatalog.sections {
            #expect(!section.entries.isEmpty, "空分组：\(section.id.rawValue)")
        }

        let covered = Set(GuideCatalog.sections.map(\.id))
        #expect(covered == Set(GuideSectionID.allCases), "有分组没有出现在目录里")
        #expect(GuideCatalog.allEntries.count == 16, "条目数变化：\(GuideCatalog.allEntries.count)")
        #expect(GuideCatalog.sections.count == 6, "分组数变化：\(GuideCatalog.sections.count)")
    }

    @Test("页面级帮助上下文：条目非空、id 都真实存在、无重复")
    func contextEntriesAreResolvable() {
        let knownIDs = Set(GuideCatalog.allEntries.map(\.id))

        for context in GuideContext.allCases {
            let entries = GuideCatalog.entries(for: context)
            #expect(!entries.isEmpty, "上下文没有条目：\(context.rawValue)")
            #expect(
                entries.count == context.entryIDs.count,
                "上下文有 id 指向了不存在的条目：\(context.rawValue)"
            )

            for entry in entries {
                #expect(knownIDs.contains(entry.id), "深链指向不存在的条目：\(entry.id)")
            }

            let ids = entries.map(\.id)
            #expect(Set(ids).count == ids.count, "上下文内重复条目：\(ids)")
        }
    }

    @Test("页面级帮助标题在 8 个语言都有非空文案")
    func contextTitlesExistInAllLanguages() {
        for context in GuideContext.allCases {
            let key = GuideCatalog.titleKey(for: context)
            #expect(key.hasPrefix("guide_context_title_"), "标题 key 不符合命名约定：\(key)")
            for language in Self.languages {
                let value = AppLanguageResources.localizedString(forKey: key, languageCode: language)
                #expect(value?.isEmpty == false, "缺少上下文标题：key=\(key) language=\(language)")
            }
        }
    }

    @Test("sheet 的固定文案（无障碍标签 / 说明 / 全部帮助）在 8 个语言都有非空文案")
    func contextSheetCopyExistsInAllLanguages() {
        let keys = ["guide_context_button_a11y", "guide_context_footer", "guide_context_all"]
        for key in keys {
            for language in Self.languages {
                let value = AppLanguageResources.localizedString(forKey: key, languageCode: language)
                #expect(value?.isEmpty == false, "缺少文案：key=\(key) language=\(language)")
            }
        }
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
        #expect(GuideCatalog.allEntries.contains { $0.demo == .none }, "缺少 .none 静态条目")
    }
}
