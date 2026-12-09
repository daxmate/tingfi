//
//  LyricAlignmentTextNormalizerTests.swift
//  TingFiTests
//
//  歌词对齐归一化：空白/标点/全角/大小写/emoji/繁简。
//

import Foundation
import Testing

@testable import TingFi
struct LyricAlignmentTextNormalizerTests {
    @Test("空白、标点、全角标点、大小写全部折叠")
    func foldsNoise() {
        let characters = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "  Hello,  World！！  你好，世界。 ",
            simplifyChinese: false
        )
        #expect(String(characters) == "helloworld你好世界")
    }

    @Test("emoji 与纯符号不参与匹配")
    func dropsEmoji() {
        let characters = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "爱❤️你🎵（笑）",
            simplifyChinese: false
        )
        #expect(String(characters) == "爱你笑")
    }

    @Test("NFKC：全角字母数字等价半角")
    func compatibilityMapping() {
        let characters = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "ＡＢＣ１２３",
            simplifyChinese: false
        )
        #expect(String(characters) == "abc123")
    }

    @Test("中文繁→简走项目唯一映射表；关闭时保留原字形")
    func traditionalToSimplified() {
        let simplified = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "愛與夢想",
            simplifyChinese: true
        )
        #expect(String(simplified) == "爱与梦想")

        let original = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "愛與夢想",
            simplifyChinese: false
        )
        #expect(String(original) == "愛與夢想")
    }

    @Test("纯标点/空白行归一化后为空")
    func punctuationOnly() {
        let characters = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "  …… —— ！？ ",
            simplifyChinese: false
        )
        #expect(characters.isEmpty)
    }

    @Test("假名/汉字原样保留（日文歌词不被当标点删掉）")
    func keepsKana() {
        let characters = LyricAlignmentTextNormalizer.normalizedCharacters(
            of: "君の名は、永遠に",
            simplifyChinese: false
        )
        #expect(String(characters) == "君の名は永遠に")
    }

    // MARK: - meaningfulOffsets（渲染侧按有效字符序号对位用）

    @Test("meaningfulOffsets：数量与 normalizedCharacters 一致（标点/空白/emoji/繁简/假名）")
    func meaningfulOffsetsMatchNormalizedCount() {
        let samples = [
            "  Hello,  World！！  你好，世界。 ",
            "爱❤️你🎵（笑）",
            "ＡＢＣ１２３",
            "愛與夢想",
            "君の名は、永遠に",
            "   …… —— ！？ ",
            "Mixed 中英 text 123",
        ]
        for sample in samples {
            let display = DisplayScriptNormalizer.display(sample)
            let offsets = LyricAlignmentTextNormalizer.meaningfulOffsets(in: display)
            let normalized = LyricAlignmentTextNormalizer.normalizedCharacters(
                of: sample,
                simplifyChinese: false
            )
            #expect(offsets.count == normalized.count, "样本：\(sample)")
        }
    }

    @Test("meaningfulOffsets：下标落在显示串的有效字符上（跳过 emoji/标点）")
    func meaningfulOffsetsPointAtDisplayCharacters() {
        let text = "爱❤️你，世界"
        let offsets = LyricAlignmentTextNormalizer.meaningfulOffsets(in: text)
        let characters = Array(text)
        #expect(offsets == [0, 2, 4, 5])
        #expect(String(offsets.map { characters[$0] }) == "爱你世界")
    }

    // MARK: - credits 行过滤（2026-12-09 覆盖率回归）

    @Test("credits 名单：关键词后可跟别名/连接符再接冒号（真机漏网的 13 行）")
    func creditsWithAliasTail() {
        let credits = [
            "作词: 林孝谦",
            "制作人：陈建骐",
            "Bass：刘颖嵘",
            "和声编写／和声：Brandy田晓梅",
            "弦乐：曜爆甘音乐工作室",
            "第一小提琴：蔡曜宇／陈泱瑾／骆思云",
            "第二小提琴：朱奕宁／卢思蒨",
            "中提琴：甘威鹏／牟启东",
            "大提琴：刘涵（隐分子）／叶欲新",
            "弦乐行政：黄雨柔",
            "录音工程师：单为明／杨敏奇／刘阿洛",
            "录音助理：徐振程",
            "录音室：Lights Up Studio／玉成戏院录音室／完美声音录音室／强力录音室",
            "混音工程师：Simon Li@nOiz",
            "母带后期处理：Simon Li@nOiz",
        ]
        for line in credits {
            #expect(LyricAlignmentTextNormalizer.isNonLyricLine(line), "应过滤：\(line)")
        }
    }

    @Test("credits 过滤不误杀正文：角色词以外的冒号行照常参与对齐")
    func keepsLyricBodyLines() {
        let body = [
            "有一种悲伤",
            "是你的名字停留在我的过往",
            "成为彼此的路 多向往 怎会失去方向？",
            "Oh~ Oh~",
            "留下來：我還是我",
            "Open up: 我的心",
        ]
        for line in body {
            #expect(!LyricAlignmentTextNormalizer.isNonLyricLine(line), "不应过滤：\(line)")
        }
        // 1–2 字关键词必须紧跟冒号才算 credits。
        #expect(LyricAlignmentTextNormalizer.isNonLyricLine("OP: Sony Music"))
    }
}
