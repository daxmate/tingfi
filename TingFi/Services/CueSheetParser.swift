//
//  CueSheetParser.swift
//  TingFi
//
//  CUE 分轨（虚拟展开）的纯文本解析：无文件 IO、无数据库依赖，输入是 cue 文本，
//  输出是按 TRACK 展开的曲目数组（含起始秒 / 结束秒 / 元数据）。
//
//  口径（2026-12-08 用户拍板，B2 CUE 分轨）：
//  · 支持 FILE（可多条）、TRACK n AUDIO、TITLE / PERFORMER（专辑级与曲目级）、
//    INDEX 00/01、REM DATE / REM GENRE；其余 REM 忽略。
//  · 时间格式 MM:SS:FF，75 帧/秒；起始时间取 INDEX 01，没有 01 用 00。
//  · 结束时间 = 同一 FILE 内下一首的起始；最后一首 = nil（到文件末尾）。
//  · 非法输入给出明确错误，不崩：缺 FILE / 缺 TRACK / 时间格式错。
//
//  stableId 由「cue 文件相对路径 + 轨道号」派生（不随绝对路径 / 容器 UUID 变化），
//  同一 cue 重扫必得同一 id（见 stableId(cueStoredPath:trackNumber:)）。
//

import CryptoKit
import Foundation

/// cue 内的一个曲目（虚拟曲目），带播放窗口。
struct CueTrack: Equatable, Sendable {
    /// FILE 行的原始值（相对 cue 所在目录，或绝对路径）。
    var file: String
    var number: Int
    var title: String?
    var performer: String?
    /// INDEX 01（缺失时回落 INDEX 00；两者都缺 → 0）。
    var startSeconds: Double
    /// 同 FILE 内下一首的起始；最后一首 = nil（到文件末尾）。
    var endSeconds: Double?
}

/// 一份 cue 的解析结果。
struct CueSheet: Equatable, Sendable {
    var title: String?
    var performer: String?
    var genre: String?
    var date: String?
    var tracks: [CueTrack]

    /// 专辑年份（REM DATE 的年份部分；解析不出 = nil）。
    var year: Int? {
        guard let date else { return nil }
        let digits = String(date.prefix(4))
        guard digits.count == 4, let value = Int(digits), value > 0 else { return nil }
        return value
    }
}

enum CueSheetError: Error, Equatable {
    case missingFile
    case missingTrack
    case invalidTime(String)
    case emptySheet
}

extension CueSheetError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingFile: return "CUE has no FILE line"
        case .missingTrack: return "CUE has no TRACK line"
        case .invalidTime(let raw): return "CUE has an invalid time value: \(raw)"
        case .emptySheet: return "CUE is empty"
        }
    }
}

enum CueSheetParser {
    /// 帧/秒（cue 固定 75）。
    static let framesPerSecond = 75.0

    // MARK: - 入口

    /// 解析 cue 文本。CRLF / CR / LF 均可，首部 BOM 会被去掉。
    static func parse(_ text: String) throws -> CueSheet {
        let lines = normalizedLines(text)
        guard lines.contains(where: { !$0.isEmpty }) else { throw CueSheetError.emptySheet }

        var sheet = CueSheet(title: nil, performer: nil, genre: nil, date: nil, tracks: [])
        var currentFile: String?
        var pending: CueTrack?

        func flushTrack() {
            guard let track = pending else { return }
            pending = nil
            // 结束时间在全部曲目收集完之后统一算（需要看下一首）。
            sheet.tracks.append(track)
        }

        for line in lines {
            guard !line.isEmpty, !line.hasPrefix(";") else { continue }
            let (command, rest) = splitCommand(line)
            switch command {
            case "FILE":
                flushTrack()
                // FILE "<路径>" <类型>：只取路径 token，忽略 WAVE / MP3 / BINARY 等类型。
                let value = fileToken(rest)
                if !value.isEmpty {
                    currentFile = value
                }
            case "TRACK":
                flushTrack()
                let parts = rest.split(separator: " ").map(String.init)
                guard let number = parts.first.flatMap(Int.init) else { continue }
                let kind = parts.count > 1 ? parts[1].uppercased() : "AUDIO"
                // 数据轨（MODE1/2352 等）不是音频，直接忽略。
                guard kind == "AUDIO" else { continue }
                guard let file = currentFile else { throw CueSheetError.missingFile }
                pending = CueTrack(
                    file: file,
                    number: number,
                    title: nil,
                    performer: nil,
                    startSeconds: 0,
                    endSeconds: nil
                )
            case "INDEX":
                guard pending != nil else { continue }
                let parts = rest.split(separator: " ").map(String.init)
                guard parts.count >= 2, let indexNumber = Int(parts[0]) else {
                    throw CueSheetError.invalidTime(rest)
                }
                let seconds = try parseTime(parts[1])
                // 01 优先；00 只在还没有 01 时作起点。
                if indexNumber == 1 {
                    pending?.startSeconds = seconds
                } else if indexNumber == 0, pending?.startSeconds == 0 {
                    pending?.startSeconds = seconds
                }
            case "TITLE":
                let value = unquoted(rest)
                if pending != nil {
                    pending?.title = value.isEmpty ? nil : value
                } else if !value.isEmpty {
                    sheet.title = value
                }
            case "PERFORMER":
                let value = unquoted(rest)
                if pending != nil {
                    pending?.performer = value.isEmpty ? nil : value
                } else if !value.isEmpty {
                    sheet.performer = value
                }
            case "REM":
                applyRem(rest, to: &sheet)
            default:
                continue
            }
        }
        flushTrack()

        guard currentFile != nil else { throw CueSheetError.missingFile }
        guard !sheet.tracks.isEmpty else { throw CueSheetError.missingTrack }

        sheet.tracks = resolvedEndTimes(sheet.tracks)
        return sheet
    }

    /// 解析 cue 文件字节：UTF-8（含 BOM）优先，其次 UTF-16（含 BOM），最后 UTF-8 容错兜底。
    static func parse(data: Data) throws -> CueSheet {
        try parse(decode(data))
    }

    static func decode(_ data: Data) -> String {
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        if let utf8 = String(bytes: body, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(bytes: data, encoding: .utf16) {
            return utf16
        }
        // 兜底：Latin-1 对任意字节都可解码，保证解析器不因编码非法而崩。
        return String(bytes: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: - 时间

    /// MM:SS:FF → 秒（75 帧/秒）。秒 < 60、帧 < 75，否则视为非法。
    static func parseTime(_ raw: String) throws -> Double {
        let value = raw.trimmingCharacters(in: .whitespaces)
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let minutes = Int(parts[0]),
              let seconds = Int(parts[1]),
              let frames = Int(parts[2]),
              minutes >= 0, seconds >= 0, seconds < 60, frames >= 0, frames < 75 else {
            throw CueSheetError.invalidTime(value)
        }
        return Double(minutes) * 60 + Double(seconds) + Double(frames) / framesPerSecond
    }

    // MARK: - 身份

    /// 虚拟曲目 stableId = SHA256("cue\n<cue 相对路径>\n<轨道号>")（十六进制）。
    ///
    /// 只用 cue 的存储形态相对路径（LibraryRoot.storedPath）+ 轨道号：
    /// 绝对路径 / 数据容器 UUID / 数组下标都不参与，重扫必得同一 id。
    static func stableId(cueStoredPath: String, trackNumber: Int) -> String {
        let payload = "cue\n\(cueStoredPath)\n\(trackNumber)"
        return SHA256.hash(data: Data(payload.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: - 内部

    private static func normalizedLines(_ text: String) -> [String] {
        var body = text
        if body.hasPrefix("\u{FEFF}") {
            body = String(body.dropFirst())
        }
        return body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// 行首命令 + 其余部分。命令按大写比较。
    private static func splitCommand(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
            return (line.uppercased(), "")
        }
        let command = String(line[line.startIndex ..< space]).uppercased()
        let rest = String(line[line.index(after: space)...]).trimmingCharacters(in: .whitespaces)
        return (command, rest)
    }

    /// FILE 行的路径部分：带引号取到闭合引号（忽略后续文件类型），
    /// 不带引号取第一个空白分隔 token。
    private static func fileToken(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") {
            let body = value.dropFirst()
            if let end = body.firstIndex(of: "\"") {
                return String(body[body.startIndex ..< end])
            }
            return String(body)
        }
        return value.split(separator: " ").first.map(String.init) ?? ""
    }

    private static func unquoted(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else {
            return value
        }
        return String(value.dropFirst().dropLast())
    }

    private static func applyRem(_ rest: String, to sheet: inout CueSheet) {
        let (key, value) = splitCommand(rest)
        let cleaned = unquoted(value)
        guard !cleaned.isEmpty else { return }
        switch key {
        case "DATE":
            sheet.date = cleaned
        case "GENRE":
            sheet.genre = cleaned
        default:
            return
        }
    }

    /// 同 FILE 内下一首起始作为结束；最后一首 / 跨 FILE → nil（到文件末尾）。
    /// 结束 <= 起始（坏 cue）同样回落 nil，避免负长度窗口。
    private static func resolvedEndTimes(_ tracks: [CueTrack]) -> [CueTrack] {
        var result = tracks
        for index in tracks.indices {
            let next = index + 1
            guard tracks.indices.contains(next), tracks[next].file == tracks[index].file else {
                result[index].endSeconds = nil
                continue
            }
            let end = tracks[next].startSeconds
            result[index].endSeconds = end > tracks[index].startSeconds ? end : nil
        }
        return result
    }
}
