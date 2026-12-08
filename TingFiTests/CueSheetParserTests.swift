//
//  CueSheetParserTests.swift
//  TingFiTests
//
//  CUE 解析器（纯逻辑）表驱动测试：单/多 FILE、INDEX 00+01、缺 INDEX、非法时间、
//  BOM/CRLF、REM 元数据、缺 FILE / 缺 TRACK、帧→秒边界、stableId 稳定性。
//

import Foundation
import Testing

@testable import TingFi
struct CueSheetParserTests {
    // MARK: - 标准单 FILE 多 TRACK

    @Test("单 FILE 多 TRACK：标题/艺人取曲目级，结束时间取下一首起点")
    func singleFileMultipleTracks() throws {
        let text = """
        PERFORMER "Album Artist"
        TITLE "Album Title"
        FILE "album.flac" WAVE
          TRACK 01 AUDIO
            TITLE "First"
            PERFORMER "Singer One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Second"
            INDEX 01 03:20:37
          TRACK 03 AUDIO
            TITLE "Third"
            INDEX 01 07:45:00
        """
        let sheet = try CueSheetParser.parse(text)

        #expect(sheet.title == "Album Title")
        #expect(sheet.performer == "Album Artist")
        #expect(sheet.tracks.count == 3)
        #expect(sheet.tracks[0].file == "album.flac")
        #expect(sheet.tracks[0].number == 1)
        #expect(sheet.tracks[0].title == "First")
        #expect(sheet.tracks[0].performer == "Singer One")
        #expect(sheet.tracks[0].startSeconds == 0)
        #expect(sheet.tracks[0].endSeconds == 200 + 37.0 / 75.0)
        #expect(sheet.tracks[1].performer == nil)
        #expect(sheet.tracks[1].endSeconds == 465)
        #expect(sheet.tracks[2].endSeconds == nil)
    }

    @Test("多 FILE：跨 FILE 不串联结束时间（各自到文件末尾）")
    func multipleFiles() throws {
        let text = """
        FILE "disc1.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            INDEX 01 01:00:00
        FILE "disc2.flac" WAVE
          TRACK 03 AUDIO
            INDEX 01 00:00:00
          TRACK 04 AUDIO
            INDEX 01 02:00:00
        """
        let sheet = try CueSheetParser.parse(text)

        #expect(sheet.tracks.map(\.file) == ["disc1.flac", "disc1.flac", "disc2.flac", "disc2.flac"])
        #expect(sheet.tracks[0].endSeconds == 60)
        #expect(sheet.tracks[1].endSeconds == nil)
        #expect(sheet.tracks[2].endSeconds == 120)
        #expect(sheet.tracks[3].endSeconds == nil)
    }

    // MARK: - INDEX

    @Test("INDEX 00 + 01：起点取 INDEX 01")
    func indexZeroAndOne() throws {
        let text = """
        FILE "a.flac" WAVE
          TRACK 01 AUDIO
            INDEX 00 00:00:00
            INDEX 01 00:02:10
        """
        let sheet = try CueSheetParser.parse(text)
        #expect(sheet.tracks[0].startSeconds == 2 + 10.0 / 75.0)
    }

    @Test("只有 INDEX 00：起点回落 INDEX 00")
    func indexZeroOnly() throws {
        let text = """
        FILE "a.flac" WAVE
          TRACK 01 AUDIO
            INDEX 00 00:05:00
        """
        let sheet = try CueSheetParser.parse(text)
        #expect(sheet.tracks[0].startSeconds == 5)
    }

    @Test("缺 INDEX：起点按 0，不崩")
    func missingIndex() throws {
        let text = """
        FILE "a.flac" WAVE
          TRACK 01 AUDIO
            TITLE "No Index"
        """
        let sheet = try CueSheetParser.parse(text)
        #expect(sheet.tracks.count == 1)
        #expect(sheet.tracks[0].startSeconds == 0)
    }

    // MARK: - 非法输入

    @Test("非法时间：秒 > 59 / 帧 > 74 / 格式不对 → invalidTime")
    func invalidTimes() {
        #expect(throws: CueSheetError.invalidTime("00:60:00")) {
            _ = try CueSheetParser.parseTime("00:60:00")
        }
        #expect(throws: CueSheetError.invalidTime("00:00:75")) {
            _ = try CueSheetParser.parseTime("00:00:75")
        }
        #expect(throws: CueSheetError.invalidTime("1:2")) {
            _ = try CueSheetParser.parseTime("1:2")
        }
        #expect(throws: CueSheetError.invalidTime("aa:bb:cc")) {
            _ = try CueSheetParser.parseTime("aa:bb:cc")
        }
    }

    @Test("cue 内的非法 INDEX 时间会抛错")
    func invalidIndexTimeInSheet() {
        let text = """
        FILE "a.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:99:00
        """
        #expect(throws: CueSheetError.invalidTime("00:99:00")) {
            _ = try CueSheetParser.parse(text)
        }
    }

    @Test("缺 FILE：TRACK 出现在 FILE 之前 → missingFile")
    func missingFileLine() {
        let text = """
        TRACK 01 AUDIO
          INDEX 01 00:00:00
        """
        #expect(throws: CueSheetError.missingFile) {
            _ = try CueSheetParser.parse(text)
        }
    }

    @Test("缺 TRACK：只有 FILE → missingTrack")
    func missingTrackLine() {
        let text = "FILE \"a.flac\" WAVE\n"
        #expect(throws: CueSheetError.missingTrack) {
            _ = try CueSheetParser.parse(text)
        }
    }

    @Test("空 cue → emptySheet")
    func emptySheet() {
        #expect(throws: CueSheetError.emptySheet) {
            _ = try CueSheetParser.parse("\n   \n")
        }
    }

    // MARK: - 编码 / 换行

    @Test("BOM + CRLF：解析结果与 LF 一致")
    func bomAndCRLF() throws {
        let body = "FILE \"a.flac\" WAVE\r\n  TRACK 01 AUDIO\r\n    TITLE \"T\"\r\n    INDEX 01 00:01:00\r\n"
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(contentsOf: Array(body.utf8))

        let sheet = try CueSheetParser.parse(data: data)
        #expect(sheet.tracks.count == 1)
        #expect(sheet.tracks[0].title == "T")
        #expect(sheet.tracks[0].startSeconds == 1)
    }

    @Test("纯 CR 换行同样可解析")
    func carriageReturnOnly() throws {
        let text = "FILE \"a.flac\" WAVE\r  TRACK 01 AUDIO\r    INDEX 01 00:02:00\r"
        let sheet = try CueSheetParser.parse(text)
        #expect(sheet.tracks[0].startSeconds == 2)
    }

    // MARK: - REM

    @Test("REM DATE / GENRE 入库，其余 REM 忽略")
    func remMetadata() throws {
        let text = """
        REM GENRE "Jazz"
        REM DATE 1999-05-01
        REM COMMENT "ignored"
        REM DISCID ABCDEF
        FILE "a.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:00:00
        """
        let sheet = try CueSheetParser.parse(text)
        #expect(sheet.genre == "Jazz")
        #expect(sheet.date == "1999-05-01")
        #expect(sheet.year == 1999)
    }

    // MARK: - 时间边界

    @Test("帧→秒边界：00:00:00 = 0；99:59:74 = 5999 + 74/75")
    func frameConversionBoundaries() throws {
        #expect(try CueSheetParser.parseTime("00:00:00") == 0)
        let last = try CueSheetParser.parseTime("99:59:74")
        #expect(abs(last - (5999 + 74.0 / 75.0)) < 1e-9)
    }

    // MARK: - stableId

    @Test("stableId：同 cue + 同轨道号两次相同；不同轨道号不同")
    func stableIdDeterminism() {
        let a1 = CueSheetParser.stableId(cueStoredPath: "Albums/A/album.cue", trackNumber: 3)
        let a2 = CueSheetParser.stableId(cueStoredPath: "Albums/A/album.cue", trackNumber: 3)
        let b = CueSheetParser.stableId(cueStoredPath: "Albums/A/album.cue", trackNumber: 4)
        let c = CueSheetParser.stableId(cueStoredPath: "Albums/B/album.cue", trackNumber: 3)

        #expect(a1 == a2)
        #expect(a1 != b)
        #expect(a1 != c)
        #expect(a1.count == 64)
    }
}
