//
//  LocalizationHelper+Guide.swift
//  TingFi
//
// target: ios-only（帮助页搜索 / 曲库空状态文案；仅 iOS 视图消费）
//
//  LocalizationHelper.swift 已到 600 行结构预算上限，本批新增的
//  帮助搜索与空状态文案访问器单独成文件；入口仍是同一个 Localized。
//

import Foundation

extension Localized {
    // MARK: - 帮助页搜索
    static var guideSearchPrompt: String { "guide_search_prompt".localized }
    static var guideSearchEmptyTitle: String { "guide_search_empty_title".localized }
    static var guideSearchEmptyDetail: String { "guide_search_empty_detail".localized }

    // MARK: - 页面级帮助入口（P2b：播放页 / 歌词页 / 同步页「?」→ sheet）
    static var guideContextButtonA11y: String { "guide_context_button_a11y".localized }
    static var guideContextFooter: String { "guide_context_footer".localized }
    static var guideContextAll: String { "guide_context_all".localized }

    // MARK: - 帮助详情页（P2a 手势演示）
    static var guideDemoStaticNote: String { "guide_demo_static_note".localized }
    static var guideDetailFooter: String { "guide_detail_footer".localized }

    // MARK: - 曲库空状态（首次导入引导）
    static var libraryEmptyTitle: String { "library_empty_title".localized }
    static var libraryEmptySubtitle: String { "library_empty_subtitle".localized }
    static var libraryEmptyStep1Title: String { "library_empty_step1_title".localized }
    static var libraryEmptyStep1Detail: String { "library_empty_step1_detail".localized }
    static var libraryEmptyStep2Title: String { "library_empty_step2_title".localized }
    static var libraryEmptyStep2Detail: String { "library_empty_step2_detail".localized }
    static var libraryEmptyImportButton: String { "library_empty_import_button".localized }
    static var libraryEmptyGuideButton: String { "library_empty_guide_button".localized }
}
