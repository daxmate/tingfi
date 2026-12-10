//
//  GuideCatalog.swift
//  TingFi
//
// target: ios-only（仅帮助中心 FeatureGuideView / GuideEntryDetailView 消费；Mac 设置页不含帮助目录）
//
//  帮助中心目录的**唯一数据源**：分组、条目、文案 key、可演示动效都在这里。
//  视图层只渲染，不再内联第二份清单（此前 FeatureGuideView 内联构造条目，
//  P2a 起统一从本文件取，避免列表与详情页各写一套）。
//  titleKey / detailKey 沿用现有 feature_guide_* 文案 key，本批不改任何既有文案。
//

import Foundation

/// 条目可演示的手势 / 动效（详情页据此选演示；`.none` = 没有手势可演示，只给静态说明）
enum GuideDemoKind: Equatable {
    case artworkSwipe
    case pullClose
    case expandControls
    case tapLyrics
    case karaoke
    case none
}

/// 条目适用平台（帮助页目前只编 iOS；macOS 留给后续桌面帮助页）
enum GuidePlatform {
    case iOS
    case macOS
}

/// 目录分组（分组标题复用现有 feature_guide_section_* 文案）
enum GuideSectionID: String, CaseIterable, Identifiable {
    case player
    case lyrics
    case controls
    case smart
    case sync
    case misc

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .player: return "feature_guide_section_player"
        case .lyrics: return "feature_guide_section_lyrics"
        case .controls: return "feature_guide_section_controls"
        case .smart: return "feature_guide_section_smart"
        case .sync: return "feature_guide_section_sync"
        case .misc: return "feature_guide_section_misc"
        }
    }
}

/// 页面级帮助入口的上下文：播放页 / 全屏歌词页 / 同步设置页的「?」按钮只列本页相关条目（P2b）。
/// 条目一律**按 id 引用** `GuideCatalog` 里的既有条目，不复制条目、也不新建第二份清单；
/// id 是否存在由 GuideCatalogTests 守护。
enum GuideContext: String, CaseIterable {
    case playback
    case lyrics
    case sync

    /// 本页相关条目 id（顺序即 sheet 内的展示顺序）
    var entryIDs: [String] {
        switch self {
        case .playback: return ["swipe_artwork", "pull_to_close", "expand_controls", "order_modes"]
        case .lyrics: return ["open_full_lyrics", "search_lyrics", "karaoke_start", "karaoke_controls", "karaoke_exit"]
        case .sync: return ["sync_pairing", "sync_result"]
        }
    }

    /// sheet 导航标题 key
    var titleKey: String {
        switch self {
        case .playback: return "guide_context_title_playback"
        case .lyrics: return "guide_context_title_lyrics"
        case .sync: return "guide_context_title_sync"
        }
    }
}

/// 一条帮助条目（id 为稳定 snake_case，用作导航值与测试定位，不再用 UUID）
struct GuideEntry: Identifiable {
    let id: String
    let icon: String
    let titleKey: String
    let detailKey: String
    let demo: GuideDemoKind
    let platforms: Set<GuidePlatform>
}

/// 一个目录分组
struct GuideCatalogSection: Identifiable {
    let id: GuideSectionID
    let entries: [GuideEntry]

    var titleKey: String { id.titleKey }
}

/// 帮助中心目录（顺序 / icon / 文案 key 与 P0 内联清单逐条一致）
enum GuideCatalog {
    static let sections: [GuideCatalogSection] = [
        GuideCatalogSection(
            id: .player,
            entries: [
                entry("swipe_artwork", "arrow.left.and.right", .artworkSwipe),
                entry("pull_to_close", "arrow.down", .pullClose),
                entry("expand_controls", "chevron.up.chevron.down", .expandControls),
            ]
        ),
        GuideCatalogSection(
            id: .lyrics,
            entries: [
                entry("open_full_lyrics", "text.quote", .tapLyrics),
                entry("search_lyrics", "magnifyingglass", .tapLyrics),
                entry("karaoke_start", "hand.tap", .karaoke),
                entry("karaoke_controls", "quote.bubble", .karaoke),
                entry("karaoke_exit", "arrow.uturn.backward", .karaoke),
            ]
        ),
        GuideCatalogSection(
            id: .controls,
            entries: [
                entry("order_modes", "repeat", .none),
            ]
        ),
        GuideCatalogSection(
            id: .smart,
            entries: [
                entry("smart_source", "sparkles", .none),
                entry("smart_where", "rectangle.grid.2x2", .none),
            ]
        ),
        GuideCatalogSection(
            id: .sync,
            entries: [
                entry("sync_pairing", "qrcode", .none),
                entry("sync_result", "arrow.triangle.2.circlepath", .none),
            ]
        ),
        GuideCatalogSection(
            id: .misc,
            entries: [
                entry("eq", "slider.horizontal.3", .none),
                entry("dark_mode", "moon.fill", .none),
                entry("import", "folder", .none),
            ]
        ),
    ]

    /// 全部条目（展平；供测试与概览使用）
    static var allEntries: [GuideEntry] { sections.flatMap(\.entries) }

    /// 某个页面上下文相关的条目（按 id 引用全量目录；找不到的 id 直接丢弃，
    /// 是否漏配由 GuideCatalogTests 的全量断言拦截）
    static func entries(for context: GuideContext) -> [GuideEntry] {
        let byID = Dictionary(allEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return context.entryIDs.compactMap { byID[$0] }
    }

    /// 某个页面上下文的 sheet 导航标题 key
    static func titleKey(for context: GuideContext) -> String {
        context.titleKey
    }

    /// key 命名约定：`feature_guide_<id>_title` / `feature_guide_<id>_detail`。
    /// 约定是否被 8 语资源兑现，由 GuideCatalogTests 全量校验（不在此处复制 key 表）。
    private static func entry(_ id: String, _ icon: String, _ demo: GuideDemoKind) -> GuideEntry {
        GuideEntry(
            id: id,
            icon: icon,
            titleKey: "feature_guide_\(id)_title",
            detailKey: "feature_guide_\(id)_detail",
            demo: demo,
            platforms: [.iOS]
        )
    }
}
