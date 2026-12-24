//
//  MacTableRowSeparatorHidingTests.swift
//  TingFiMacTests
//
//  列表去行分隔线（2026-12-24）的防回归契约：
//  ① 系统行分隔线绘制层由 MacTableRowHighlight 内的 MacTableRowSeparatorHiding 统一隐藏；
//  ② 行探针刷新路径必须调用它（否则滚动复用后线会回来）；
//  ③ 两个曲目 Table（曲库 / 网络曲库）都走 MacTableRowHighlight，不另写 AppKit 桥接。
//
//  TingFiMacTests 不链接 App target（见 WebDAVEntryListModelTests 头注）→ 这里做源码契约断言。
//

import XCTest

final class MacTableRowSeparatorHidingTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 隐藏入口存在、按类名匹配、refresh 里调用、且是隐藏而非删视图。
    func testRowHighlightHidesSystemSeparatorViews() throws {
        let highlight = try source("TingFi/Mac/MacTableRowHighlight.swift")
        XCTAssertTrue(highlight.contains("enum MacTableRowSeparatorHiding"), "行分隔线隐藏要有唯一命名入口")
        XCTAssertTrue(highlight.contains("RowSeparator"), "按类名匹配系统行分隔线绘制层（_NSTableRowSeparatorDrawingView）")
        XCTAssertTrue(
            highlight.contains("MacTableRowSeparatorHiding.hide(in: rowView)"),
            "refresh() 每次同步都藏一次：滚动复用换行后线不会回来"
        )
        XCTAssertTrue(highlight.contains("subview.isHidden = true"), "隐藏子视图，不删系统视图")
    }

    /// 防分叉：只有 MacTableRowHighlight.swift 认识 RowSeparator，别处不得再写第二套。
    func testSeparatorHidingIsSingleEntryPoint() throws {
        let roots = ["TingFi/Mac", "TingFi/Views"]
        var offenders: [String] = []
        for root in roots {
            let url = repoRoot.appendingPathComponent(root)
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" } ?? []
            for file in files where file.lastPathComponent != "MacTableRowHighlight.swift" {
                let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                if text.contains("RowSeparatorDrawingView") || text.contains("MacTableRowSeparatorHiding") {
                    offenders.append(file.lastPathComponent)
                }
            }
        }
        XCTAssertTrue(offenders.isEmpty, "行分隔线隐藏只允许在 MacTableRowHighlight.swift：\(offenders)")
    }

    /// 曲库 Table 与网络曲库 Table 共用同一行探针（两处都不自己找 NSTableRowView）。
    func testAllTablesRouteThroughRowHighlight() throws {
        let trackList = try source("TingFi/Mac/MacTrackListView.swift")
        XCTAssertTrue(trackList.contains("MacTableRowHighlight("), "曲库 Table 走统一行探针")
        let remote = try source("TingFi/Views/OnlineLibrary/RemoteLibraryRowViews.swift")
        XCTAssertTrue(remote.contains("MacTableRowHighlight("), "网络曲库 Table 走统一行探针")
        XCTAssertFalse(trackList.contains("NSTableRowView"), "曲库 Table 不另写 AppKit 行桥接")
        XCTAssertFalse(remote.contains("NSTableRowView"), "网络曲库 Table 不另写 AppKit 行桥接")
    }
}
