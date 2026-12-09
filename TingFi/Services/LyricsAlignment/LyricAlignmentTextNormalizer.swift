//
//  LyricAlignmentTextNormalizer.swift
//  TingFi
//
//  对齐前的文本归一化：NFKC + 小写 + 去空白/标点/符号 + 中文繁→简。
//  只用于「比较」；落库永远是原始歌词文本。
//

import CryptoKit
import Foundation

enum LyricAlignmentTextNormalizer {
    // MARK: - 公开入口

    /// 归一化后的完整字符串（保留空白与标点，仅做等价化）。
    static func normalizedText(of text: String, simplifyChinese: Bool) -> String {
        var value = text.precomposedStringWithCompatibilityMapping
        if simplifyChinese {
            value = simplified(value)
        }
        return value.lowercased()
    }

    /// 逐字符归一化结果：只保留字母/数字（空白、标点、符号、emoji 全丢）。
    ///
    /// 用 Character（字形簇）而不是 Unicode.Scalar：emoji / 组合音标是多个
    /// scalar，按 scalar 切会把一个显示字符拆成多个匹配单位。
    static func normalizedCharacters(of text: String, simplifyChinese: Bool) -> [Character] {
        normalizedText(of: text, simplifyChinese: simplifyChinese).filter(isMeaningful)
    }

    /// 有效字符在「显示文本」里的 Character 偏移（下标序 = 该行 normalizedCharacters 的序号）。
    ///
    /// 与 `normalizedCharacters` **同口径**（NFKC + 小写 + `isMeaningful`），但按 Character 逐个
    /// 归一，保证返回的下标能直接索引传入的字符串：渲染侧传入 `DisplayScriptNormalizer.display(text)`，
    /// 下标就落在屏幕上那串字形上。一个显示字符兼容分解出多个有效字符时（如 ½ → 1⁄2），
    /// 同一偏移重复出现，保证 count 与 `normalizedCharacters` 一致。
    /// 契约：`meaningfulOffsets(in: DisplayScriptNormalizer.display(text)).count`
    /// == `normalizedCharacters(of: text, simplifyChinese: false).count`（见 Normalizer 测试）。
    static func meaningfulOffsets(in text: String) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(text.count)
        for (offset, character) in text.enumerated() {
            let normalized = normalizedText(of: String(character), simplifyChinese: false)
            offsets.append(contentsOf: repeatElement(offset, count: normalized.filter(isMeaningful).count))
        }
        return offsets
    }

    /// 该字符是否参与匹配（含任一个字母或数字即可）。
    ///
    /// 用 Unicode 通用类别白名单，而不是 CharacterSet.letters：
    /// 后者会把 ❤️（U+2764，Other Symbol）也算成「字母」，emoji 会污染匹配。
    static func isMeaningful(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                 .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                return true
            default:
                return false
            }
        }
    }

    // MARK: - 繁→简

    /// 繁→简。
    ///
    /// 复用项目唯一数据源 DisplayScriptNormalizer.toSimplified（OpenCC TSCharacters，
    /// 已由 CharacterMapResourceTests 逐键校验），**不另建映射表、也不用 ICU
    /// StringTransform**：两套映射会让「显示字形」和「对齐归一化」漂移，
    /// 而且 iOS 18 上 ICU 繁简 transform 的可用性没有工程内保证。
    static func simplified(_ text: String) -> String {
        DisplayScriptNormalizer.toSimplified(text)
    }

    // MARK: - 非歌词行

    /// credits 行行首关键词（中英双语，含繁简两体）。
    ///
    /// 只列「角色词」——关键词与冒号之间允许连接符 / 别名（见 `creditRoleTailLimit`），
    /// 所以「和声编写／和声：」「录音工程师：」「母带后期处理：」都由基础词覆盖，
    /// 不必为每种写法各加一条。
    static let creditsPrefixes: [String] = [
        "作词", "作詞", "作曲", "编曲", "編曲", "制作人", "製作人", "配唱",
        "制作协力", "製作協力", "键盘", "鍵盤", "吉他", "贝斯", "貝斯", "鼓",
        "和声", "和聲", "录音", "錄音", "混音", "母带", "母帶", "出品",
        "监制", "監製", "发行", "發行", "统筹", "統籌", "策划", "策劃",
        "企划", "企劃", "文案", "设计", "設計", "视觉", "視覺", "摄影", "攝影",
        "导演", "導演", "弦乐", "弦樂", "小提琴", "第一小提琴", "第二小提琴",
        "中提琴", "大提琴", "低音提琴", "钢琴", "鋼琴", "合成器", "打击乐", "打擊樂",
        "萨克斯", "长笛", "口琴", "人声", "人聲", "特别鸣谢", "特別鳴謝",
        "op", "sp",
        "producer", "composer", "lyricist", "arranger", "mixing", "mastering",
        "bass", "drums", "guitar", "piano", "keyboard", "strings", "violin",
        "viola", "cello", "vocals", "choir", "conductor", "orchestra",
        "recorded", "recording", "studio", "label", "copyright", "published",
        "design", "photography", "director",
    ]

    /// 对齐产物的源文本指纹：逐行归一化（繁→简、小写、去标点空白）后按换行拼接的 SHA256。
    /// 时间戳不参与，因此「对齐前后」同一份文本的指纹相同。
    static func sourceTextHash(ofLines texts: [String]) -> String {
        let joined = texts
            .map { normalizedText(of: $0, simplifyChinese: true) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 关键词与冒号之间允许的最大字符数（容纳「和声编写／和声：」这类连接写法）。
    private static let creditRoleTailLimit = 12

    /// 该行不参与对齐：空行，或「关键词 + 冒号」的 credits 短行。
    ///
    /// 2026-12-09 真机回归（整轨 cue 第 1 首「有一种悲伤」）：歌词尾部 13 行制作名单
    /// （「Bass：…」「第一小提琴：…」「录音室：…」）共占 174/377 个有效字符，却永远不会被
    /// ASR 命中 → 覆盖率被钉在 0.477，55% 门槛永远过不了。旧规则只认「关键词后**紧跟**冒号」，
    /// 连接符 / 别名写法全部漏网。现在允许关键词后先跟别名再冒号，但冒号必须出现在前
    /// `creditRoleTailLimit` 个字符内——正文行几乎不会满足「角色词 + 短别名 + 冒号」。
    /// 1–2 个字符的 ASCII 关键词（op / sp）信息量太低，仍要求紧跟冒号，避免「Open up: …」误杀；
    /// 中文两字角色词（录音 / 母带 / 和声 / 弦乐）照常允许别名。
    static func isNonLyricLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard trimmed.count <= 60 else { return false }
        let lowered = trimmed.lowercased()
        for prefix in creditsPrefixes where lowered.hasPrefix(prefix) {
            let rest = lowered.dropFirst(prefix.count)
            if prefix.count <= 2, prefix.allSatisfy({ $0.isASCII }) {
                let direct = rest.drop(while: { $0 == " " || $0 == "\t" })
                if direct.first == ":" || direct.first == "：" { return true }
                continue
            }
            guard let colon = rest.firstIndex(where: { $0 == ":" || $0 == "：" }),
                  rest.distance(from: rest.startIndex, to: colon) <= creditRoleTailLimit
            else { continue }
            let value = rest[rest.index(after: colon)...]
            if value.contains(where: { !$0.isWhitespace }) { return true }
        }
        return false
    }
}
