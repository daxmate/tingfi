//
//  LyricRowEquatableContractTests.swift
//  TingFiTests
//
//  形状契约：Mac 歌词行 `LyricRow` 的 `==` 必须覆盖**全部渲染输入字段**（2026-12-07 立）。
//
//  背景：歌词页按播放 tick 4Hz 重算父视图 body；`LyricRow(...).equatable()` 只在 `==` 为
//  false 时才重算该行 body。若以后给 `LyricRow` 加了渲染输入字段却忘了进 `==`，
//  该字段的变化会被**静默吞掉**（UI 不更新，且单测/编译都不会红）——本次最容易回归的点。
//
//  为什么是源码形状契约而不是构造实例做 `==` 单测：`LyricRow` 只编进 TingFiMac target，
//  `TingFiMacTests` 是独立 bundle（无 TEST_HOST / 无 @testable import），
//  把整条 Mac 歌词视图栈编进测试包不现实。形状契约直接锁「字段集合 == 比较集合」，
//  正是这里要防的失败模式。扫描器 fail-closed：读不到文件即抛错。
//

import Foundation
import Testing

@Suite("歌词行 LyricRow 相等契约")
struct LyricRowEquatableContractTests {
    /// 行视图定义所在文件（仓库相对路径）
    static let rowFile = "TingFi/Mac/MacLyricsView+Emphasis.swift"
    /// 父视图（挂 .equatable() 的地方）
    static let parentFile = "TingFi/Mac/MacLyricsView+SyncedLyrics.swift"
    /// 明确**不参与比较**的存储字段（只做回调 / 引用，不改变任何像素）
    /// 新增豁免必须显式加到这里 —— 这是「确实不该比较」的人为决定，不是漏写。
    static let notCompared: Set<String> = ["probe", "onTap"]

    @Test("LyricRow 的每个存储输入字段都参与 ==")
    func everyStoredFieldIsCompared() throws {
        let lines = try Self.lines(of: Self.rowFile)
        let fields = Self.storedFields(in: lines)
        #expect(
            fields.count >= 10,
            "解析到的 LyricRow 存储字段过少（\(fields.count) 个）= 解析规则或结构已变，契约形同虚设"
        )
        let compared = Self.comparedFields(in: lines)
        #expect(!compared.isEmpty, "== 里没解析到任何 lhs.x == rhs.x（解析规则或结构已变）")

        let missing = fields.subtracting(compared).subtracting(Self.notCompared)
        #expect(
            missing.isEmpty,
            "LyricRow 的渲染输入字段没有进 ==（该字段变化会被静默吞掉）：\(missing.sorted())"
        )
        let stale = Self.notCompared.subtracting(fields)
        #expect(stale.isEmpty, "豁免名单指向已不存在的字段（改名后没同步）：\(stale.sorted())")
        let unknown = compared.subtracting(fields)
        #expect(unknown.isEmpty, "== 比较了 LyricRow 上不存在的字段：\(unknown.sorted())")
    }

    @Test("父视图仍然用 .equatable() 包行，且不再每帧建下标数组")
    func parentWrapsRowsWithEquatable() throws {
        // 只看代码行：注释里提到旧写法（说明「为什么改」）不应算违规
        let source = try Self.codeLines(of: Self.parentFile).joined(separator: "\n")
        #expect(
            source.contains(".equatable()"),
            "歌词行没被 .equatable() 包起来 → 4Hz 刷新会重算全部行（本轮优化作废）"
        )
        #expect(
            !source.contains("Array(lines.enumerated())"),
            "又在每帧把 lines 拼成下标数组（应继续用 lines.indices）"
        )
    }

    @Test("空阴影不挂修饰符、几何探针只挂高亮行")
    func rowUsesConditionalShadowAndProbe() throws {
        let source = try Self.codeLines(of: Self.rowFile).joined(separator: "\n")
        #expect(
            source.contains("LyricGlowShadow(radius:"),
            "主行阴影没走条件挂载 → 每行都在挂一个不可见的空阴影"
        )
        #expect(
            source.contains("ActiveRowCenterProbe(probe:"),
            "高亮行几何探针不存在（居中重锚会失去实测数据源）"
        )
    }

    // MARK: - 源码扫描

    enum ScanError: Error, CustomStringConvertible {
        case unreadable(String)

        var description: String {
            switch self {
            case let .unreadable(path): return "形状契约无法读取（fail-closed）：\(path)"
            }
        }
    }

    static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static func text(of relativePath: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ScanError.unreadable(relativePath)
        }
        return text
    }

    static func lines(of relativePath: String) throws -> [String] {
        try text(of: relativePath).components(separatedBy: "\n")
    }

    /// 去掉整行注释后的代码行（防「注释里提一句」误判 / 骗绿）
    static func codeLines(of relativePath: String) throws -> [String] {
        try lines(of: relativePath).filter {
            let trimmed = $0.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("//")
        }
    }

    /// 取 `start` 命中行到第一行恰为 `endLine` 的内容（含两端）
    static func block(_ lines: [String], from start: (String) -> Bool, endLine: String) -> [String] {
        guard let begin = lines.firstIndex(where: start) else { return [] }
        guard let end = lines[(begin + 1)...].firstIndex(where: { $0 == endLine }) else { return [] }
        return Array(lines[begin ... end])
    }

    /// `struct LyricRow` 体内的存储字段（`let name: Type`，4 空格缩进）
    static func storedFields(in lines: [String]) -> Set<String> {
        let body = block(lines, from: { $0.hasPrefix("struct LyricRow: View, Equatable {") }, endLine: "}")
        var fields: Set<String> = []
        for line in body {
            guard line.hasPrefix("    let ") else { continue }
            let rest = line.dropFirst("    let ".count)
            guard let colon = rest.firstIndex(of: ":") else { continue }
            let name = rest[rest.startIndex ..< colon].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty,
                  name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            fields.insert(name)
        }
        return fields
    }

    /// `static func ==` 里被比较的字段（要求 `lhs.x == rhs.x` 成对）
    static func comparedFields(in lines: [String]) -> Set<String> {
        let body = block(lines, from: { $0.contains("static func == (lhs: LyricRow, rhs: LyricRow) -> Bool {") }, endLine: "    }")
        var compared: Set<String> = []
        for line in body {
            for part in line.components(separatedBy: "&&") {
                let segment = part.trimmingCharacters(in: .whitespaces)
                guard segment.hasPrefix("lhs."), segment.contains(" == rhs.") else { continue }
                let halves = segment.components(separatedBy: " == ")
                guard halves.count == 2,
                      halves[0].hasPrefix("lhs."),
                      halves[1].hasPrefix("rhs.") else { continue }
                let left = String(halves[0].dropFirst("lhs.".count))
                let right = String(halves[1].dropFirst("rhs.".count))
                // 只认「同一字段左右对称」的比较（lhs.a == rhs.b 视为漏写字段名）
                if left == right { compared.insert(left) }
            }
        }
        return compared
    }
}
