//
//  LyricsModels.swift
//  TingFi
//
//  歌词数据模型（LyricsLine / Lyrics / 来源枚举）。
//

import Foundation

/// 单个「有效字符」的演唱时间（秒）。
///
/// 有效字符 = 对齐归一化后保留下来的字符（NFKC、小写、只留字母数字、中文繁→简），
/// 与显示字符串的下标**不是**一回事：渲染侧要先用
/// `LyricAlignmentTextNormalizer.meaningfulOffsets(in: displayText)` 换成显示字符串偏移。
struct LyricCharTiming: Codable, Equatable, Sendable {
    /// 该字符起始时间（秒）。
    let start: TimeInterval
    /// 该字符结束时间（秒）。
    let end: TimeInterval
}

struct LyricsLine: Equatable, Codable {
    let timestamp: TimeInterval?
    let text: String
    /// 中文翻译（网易云 tlyric 按时间戳合并，桌面版 text = [原文, 罗马音, 翻译] 的 iOS 等价物）
    var translation: String?
    /// 罗马音（网易云 romalrc 按时间戳合并，桌面版 text[1] 的 iOS 等价物）；
    /// 仅日语等有罗马音数据的曲目非空 —— 无数据即 nil，UI 不占位。
    /// 可选字段：旧的手动歌词 / 歌词缓存 JSON 无此键（decodeIfPresent 得 nil），向后兼容。
    var roman: String?
    /// 逐字时间：顺序 = 该行归一化有效字符序号（0..<n），**不是**显示字符串下标；
    /// 渲染侧用 `LyricAlignmentTextNormalizer.meaningfulOffsets` 对位。
    /// 可选字段：只有自动对齐产物才有；旧歌词缓存 / 局域网同步对端无此键
    /// （decodeIfPresent 得 nil），旧端忽略未知键，向后兼容。
    var charTimings: [LyricCharTiming]?
}

struct Lyrics: Codable {
    let plainLyrics: String
    let syncedLyrics: [LyricsLine]
    let isInstrumental: Bool
    let source: LyricsSource
    /// 生成 aligned 歌词时所用「未对齐源文本」的 SHA256（仅 aligned 产物有值）。
    /// 可选字段：旧文件 / LAN 同步对端无此键（decodeIfPresent 得 nil），向后兼容。
    var alignedSourceTextHash: String?
    /// 该歌词是「自制歌词」（ASR 生成草稿后用户确认保存）而非外部曲库/内嵌歌词。
    /// 只加可选字段、不新增 LyricsSource case：旧端 / LAN 同步对端无此键时解为 nil，
    /// 语义等同「非自制」；不改变 source 的既有含义。
    var isGenerated: Bool?

    enum LyricsSource: String, Codable {
        case embedded
        case netease
        case lrclib
        case none
    }
}
