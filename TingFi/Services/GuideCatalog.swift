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
enum GuideDemoKind: CaseIterable, Hashable {
    case artworkSwipe
    case pullClose
    case expandControls
    /// 进入全屏歌词：小歌词窗单击，或播放页任意处左滑
    case openFullLyrics
    /// 歌词搜索：播放页任意处右滑
    case searchLyrics
    /// 跟唱·开启：全屏歌词页任意位置双击 → 控制条升起、逐字高亮开始
    case karaokeEnter
    /// 跟唱·操作：单击歌词行跳句、AB 区间、倍速 / 单句循环
    case karaokeControls
    /// 跟唱·退出：再次双击 → 逐字高亮停住、控制条收起
    case karaokeExit
    /// 播放顺序四态：顺序 → 随机 → 循环列表 → 单曲循环（点击顺序键循环）
    case orderModes
    /// 媒体库 → 播放列表 → 智能歌单四张卡 → 最近播放（smart_source + smart_where 共用）
    case smartLibrary
    /// 设置 → 同步 → 添加主机 → 扫码 → 确认 → 等待批准 → 配对完成
    case syncPairing
    /// 设置 → 同步 →「数据」区：四行计数 + 缺口 + 点开解释
    case syncResult
    /// 设置 → 音频引擎与解码 → 图示均衡器 → 选预设（自动开启）→ 自定义 10 段
    case eqSettings
    /// 设置 → 外观 → 强制深色模式（布尔开关）→ 整机翻黑 / 翻回
    case appearance
    /// 空曲库 → 打开文件 → 正在处理 → 列表多一行 → toast
    case importFiles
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
                entry("open_full_lyrics", "text.quote", .openFullLyrics),
                entry("search_lyrics", "magnifyingglass", .searchLyrics),
                entry("karaoke_start", "hand.tap", .karaokeEnter),
                entry("karaoke_controls", "quote.bubble", .karaokeControls),
                entry("karaoke_exit", "arrow.uturn.backward", .karaokeExit),
            ]
        ),
        GuideCatalogSection(
            id: .controls,
            entries: [
                entry("order_modes", "repeat", .orderModes),
            ]
        ),
        GuideCatalogSection(
            id: .smart,
            entries: [
                entry("smart_source", "sparkles", .smartLibrary),
                // 两条共用同一演示（用户 2026-12-10 拍板「10 和 11 合并」）
                entry("smart_where", "rectangle.grid.2x2", .smartLibrary),
            ]
        ),
        GuideCatalogSection(
            id: .sync,
            entries: [
                entry("sync_pairing", "qrcode", .syncPairing),
                entry("sync_result", "arrow.triangle.2.circlepath", .syncResult),
            ]
        ),
        GuideCatalogSection(
            id: .misc,
            entries: [
                entry("eq", "slider.horizontal.3", .eqSettings),
                entry("dark_mode", "moon.fill", .appearance),
                entry("import", "folder", .importFiles),
            ]
        ),
    ]

    /// 全部条目（展平；供测试与概览使用）
    static var allEntries: [GuideEntry] { sections.flatMap(\.entries) }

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
