//
//  LocalizationHelper+Practice.swift
//  TingFi
//
// target: ios-only（帮助中心「手势练习场」文案；仅 iOS 视图消费）
//
//  LocalizationHelper.swift 已到 600 行结构预算上限，练习场文案访问器单独成文件；
//  入口仍是同一个 Localized。
//

import Foundation

extension Localized {
    // MARK: - 入口卡片

    static var practiceTitle: String { "practice_title".localized }
    static var practiceSubtitle: String { "practice_subtitle".localized }
    static var practiceStart: String { "practice_start".localized }
    static var practiceCompleted: String { "practice_completed".localized }

    /// 「第 N 关 / 共 3 关」
    static func practiceLevel(_ current: Int, _ total: Int) -> String {
        "practice_level_format".localized(with: current, total)
    }

    static var practiceSkip: String { "practice_skip".localized }
    static var practiceNext: String { "practice_next".localized }
    static var practiceClose: String { "practice_close".localized }

    // MARK: - 第 1 关（左右滑切歌）

    static var practiceSwipeTitle: String { "practice_swipe_title".localized }
    static var practiceSwipeHint: String { "practice_swipe_hint".localized }
    static var practiceSwipeSuccess: String { "practice_swipe_success".localized }

    /// 示例曲目标题（1…3 循环）
    static func practiceSample(_ index: Int) -> String {
        "practice_sample_\(index)".localized
    }

    // MARK: - 第 2 关（上滑展开控制）

    static var practiceExpandTitle: String { "practice_expand_title".localized }
    static var practiceExpandHint: String { "practice_expand_hint".localized }
    static var practiceExpandSuccess: String { "practice_expand_success".localized }
    static var practiceExpandVolume: String { "practice_expand_volume".localized }
    static var practiceExpandEQ: String { "practice_expand_eq".localized }
    static var practiceExpandRepeat: String { "practice_expand_repeat".localized }

    // MARK: - 第 3 关（点歌词进跟唱）

    static var practiceKaraokeTitle: String { "practice_karaoke_title".localized }
    static var practiceKaraokeHint: String { "practice_karaoke_hint".localized }
    static var practiceKaraokeSuccess: String { "practice_karaoke_success".localized }

    /// 示例歌词第 1…5 行
    static func practiceKaraokeLine(_ index: Int) -> String {
        "practice_karaoke_line\(index)".localized
    }

    // MARK: - 完成页

    static var practiceCompleteTitle: String { "practice_complete_title".localized }
    static var practiceCompleteSubtitle: String { "practice_complete_subtitle".localized }
    static var practiceBadge: String { "practice_badge".localized }
    static var practiceBadgeNote: String { "practice_badge_note".localized }
    static var practiceGoPlayer: String { "practice_go_player".localized }
    static var practiceAgain: String { "practice_again".localized }
    static var practiceFooter: String { "practice_footer".localized }
}
