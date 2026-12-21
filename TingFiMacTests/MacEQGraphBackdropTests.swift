//
//  MacEQGraphBackdropTests.swift
//  TingFiMacTests
//
//  EQ 曲线图背景接毛玻璃的 fail-closed 契约（2026-12-22）：
//  ① 两个 Mac EQ 编辑器壳的曲线底必须经统一入口 MacEQGraphBackdrop.resolve 取，
//     不得再硬编码 Color(nsColor: .controlBackgroundColor)（读源码，剥注释/字符串后判定）；
//  ② 解析函数纯逻辑断言：设置窗 flag / 主窗 flag / 都 false 三种输入。
//

import Foundation
import Testing

@Suite("EQ 曲线图背景毛玻璃契约")
struct MacEQGraphBackdropTests {
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let macShellPaths = [
        "TingFi/Mac/MacGraphicEQ10BandEditorView.swift",
        "TingFi/Mac/MacManualEQEditorView.swift",
    ]
    static let hardcodedBackground = "Color(nsColor: .controlBackgroundColor)"
    static let entryToken = "MacEQGraphBackdrop.resolve("

    enum ContractError: Error, CustomStringConvertible {
        case fileUnreadable(String)

        var description: String {
            switch self {
            case let .fileUnreadable(path):
                return "契约扫描文件读不到（fail-closed）：\(path)"
            }
        }
    }

    static func readSource(_ relativePath: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ContractError.fileUnreadable(relativePath)
        }
        return text
    }

    @Test("Mac EQ 编辑器壳的曲线底经统一入口取，不再硬编码系统色")
    func macShellsUseUnifiedBackdrop() throws {
        for path in Self.macShellPaths {
            let code = MacGlassPresentationContract.stripCommentsAndStrings(try Self.readSource(path))
            #expect(!code.contains(Self.hardcodedBackground), "\(path) 仍硬编码 \(Self.hardcodedBackground)")
            #expect(code.contains(Self.entryToken), "\(path) 曲线底未走统一入口 \(Self.entryToken)")
        }
    }

    @Test("判定自证：注释与字符串里的硬编码不算违规，真实代码行必命中")
    func hardcodedDetectionSelfCheck() {
        let commentAndString = "// \(Self.hardcodedBackground)\nlet text = \"\(Self.hardcodedBackground)\""
        #expect(!MacGlassPresentationContract.stripCommentsAndStrings(commentAndString).contains(Self.hardcodedBackground))
        let realCode = "graphBackground: \(Self.hardcodedBackground),"
        #expect(MacGlassPresentationContract.stripCommentsAndStrings(realCode).contains(Self.hardcodedBackground))
    }

    @Test("解析函数：任一玻璃 flag 为真 → 材质；都 false → 系统色")
    func resolveStyle() {
        #expect(MacEQGraphBackdrop.resolve(settingsGlass: true, windowGlass: false) == .material)
        #expect(MacEQGraphBackdrop.resolve(settingsGlass: false, windowGlass: true) == .material)
        #expect(MacEQGraphBackdrop.resolve(settingsGlass: true, windowGlass: true) == .material)
        #expect(MacEQGraphBackdrop.resolve(settingsGlass: false, windowGlass: false) == .systemControlBackground)
    }
}
