//
//  SMBEntryListModelTests.swift
//  TingFiMacTests
//
//  网络曲库 SMB 批次 SMB-3 · 浏览页列表纯逻辑单测（2026-12-22）：
//  SMBEntry 分类 / 筛选 / 排序（目录恒优先 / 未知值恒末尾 / 同值稳定）/ 菜单可用项。
//  TingFiMacTests 直接编译生产纯逻辑源码（无 @testable import）。
//

import Foundation
import Testing

private func makeSMBEntry(
    _ name: String,
    isDirectory: Bool = false,
    size: Int64? = nil,
    modified: Date? = nil
) -> SMBEntry {
    SMBEntry(name: name, isDirectory: isDirectory, size: size, modifiedDate: modified)
}

private func names(_ entries: [SMBEntry]) -> [String] {
    entries.map(\.name)
}

@Suite("SMB 浏览页列表纯逻辑")
struct SMBEntryListModelTests {
    @Test("条目分类：目录优先（即使名叫 .mp3）；音频走扩展名白名单；其余归其它文件")
    func entryKinds() {
        #expect(makeSMBEntry("Live.mp3", isDirectory: true).kind == .directory)
        #expect(makeSMBEntry("a.mp3").kind == .audio)
        #expect(makeSMBEntry("a.flac").kind == .audio)
        #expect(makeSMBEntry("cover.jpg").kind == .other)
        #expect(makeSMBEntry("README").kind == .other)
    }

    @Test("筛选：名称包含忽略大小写 / 变音符；类型筛选；组合；空筛选")
    func filtering() {
        let entries = [
            makeSMBEntry("Alpha.mp3"),
            makeSMBEntry("Café.flac"),
            makeSMBEntry("Folder", isDirectory: true),
            makeSMBEntry("notes.txt"),
        ]
        #expect(names(RemoteEntryFiltering.filtered(entries, filter: RemoteEntryFilter())) == names(entries))
        #expect(
            names(RemoteEntryFiltering.filtered(entries, filter: RemoteEntryFilter(nameContains: "ALP")))
                == ["Alpha.mp3"]
        )
        #expect(
            names(RemoteEntryFiltering.filtered(entries, filter: RemoteEntryFilter(nameContains: "cafe")))
                == ["Café.flac"]
        )
        #expect(
            names(RemoteEntryFiltering.filtered(entries, filter: RemoteEntryFilter(kind: .audio)))
                == ["Alpha.mp3", "Café.flac"]
        )
        #expect(
            names(RemoteEntryFiltering.filtered(entries, filter: RemoteEntryFilter(kind: .directory)))
                == ["Folder"]
        )
        #expect(
            names(RemoteEntryFiltering.filtered(entries, filter: RemoteEntryFilter(kind: .other)))
                == ["notes.txt"]
        )
        #expect(
            names(RemoteEntryFiltering.filtered(
                entries,
                filter: RemoteEntryFilter(nameContains: "cafe", kind: .audio)
            )) == ["Café.flac"]
        )
        #expect(
            names(RemoteEntryFiltering.filtered(
                entries,
                filter: RemoteEntryFilter(nameContains: "cafe", kind: .directory)
            )).isEmpty
        )
        let blank = RemoteEntryFilter(nameContains: "   ", kind: nil)
        #expect(blank.isEmpty)
        #expect(RemoteEntryFilter(nameContains: "x", kind: nil).isEmpty == false)
    }

    @Test("排序：名称 / 大小 / 修改时间 / 类型 + 升/降序 + 目录恒优先 + nil 恒排末尾")
    func sorting() {
        let a = makeSMBEntry("a.mp3", size: 100, modified: Date(timeIntervalSince1970: 100))
        let b = makeSMBEntry("b.mp3", size: 300, modified: Date(timeIntervalSince1970: 300))
        let c = makeSMBEntry("c.mp3", size: nil, modified: nil)
        let notes = makeSMBEntry("notes.txt", size: 50, modified: Date(timeIntervalSince1970: 150))
        let dir = makeSMBEntry("zdir", isDirectory: true, size: nil, modified: Date(timeIntervalSince1970: 200))
        let entries = [dir, c, b, notes, a]

        // 名称：目录恒在最先（升/降都一样），其余按名称方向
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .name, direction: .ascending)))
            == ["zdir", "a.mp3", "b.mp3", "c.mp3", "notes.txt"])
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .name, direction: .descending)))
            == ["zdir", "notes.txt", "c.mp3", "b.mp3", "a.mp3"])

        // 大小：目录恒最先；已知值按方向，nil 恒在末尾
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .size, direction: .ascending)))
            == ["zdir", "notes.txt", "a.mp3", "b.mp3", "c.mp3"])
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .size, direction: .descending)))
            == ["zdir", "b.mp3", "a.mp3", "notes.txt", "c.mp3"])

        // 修改时间：目录恒最先；其余 nil 恒在末尾
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .modifiedDate, direction: .ascending)))
            == ["zdir", "a.mp3", "notes.txt", "b.mp3", "c.mp3"])
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .modifiedDate, direction: .descending)))
            == ["zdir", "b.mp3", "notes.txt", "a.mp3", "c.mp3"])

        // 类型：目录恒在最前；其余按类型 rank（升序 音频→其它，降序 其它→音频），同类型按名称方向
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .type, direction: .ascending)))
            == ["zdir", "a.mp3", "b.mp3", "c.mp3", "notes.txt"])
        #expect(names(RemoteEntrySorting.sorted(entries, by: RemoteEntrySortSpec(field: .type, direction: .descending)))
            == ["zdir", "notes.txt", "c.mp3", "b.mp3", "a.mp3"])

        // nil spec = 保持输入顺序；先筛后排组合入口
        #expect(names(RemoteEntrySorting.sorted(entries, by: nil)) == names(entries))
        #expect(
            names(RemoteEntrySorting.displayed(
                entries,
                filter: RemoteEntryFilter(nameContains: ".mp3"),
                sort: RemoteEntrySortSpec(field: .size, direction: .descending)
            )) == ["b.mp3", "a.mp3", "c.mp3"]
        )
    }

    @Test("目录恒优先：所有字段 × 升/降序都排最前（含 size / modifiedDate 降序）")
    func directoryAlwaysFirst() {
        // 目录故意取最小 size、最早修改时间、名称排最后：非目录逻辑都会把它排到后面。
        let dir = makeSMBEntry("zdir", isDirectory: true, size: 1, modified: Date(timeIntervalSince1970: 1))
        let big = makeSMBEntry("big.mp3", size: 900, modified: Date(timeIntervalSince1970: 900))
        let small = makeSMBEntry("small.mp3", size: 10, modified: Date(timeIntervalSince1970: 10))
        let entries = [big, small, dir]

        for field in RemoteEntrySortField.allCases {
            for direction in [RemoteEntrySortDirection.ascending, .descending] {
                let sorted = RemoteEntrySorting.sorted(
                    entries,
                    by: RemoteEntrySortSpec(field: field, direction: direction)
                )
                #expect(sorted.first?.isDirectory == true)
                #expect(sorted.first?.name == "zdir")
            }
        }

        // 明确断言：降序下目录仍最先
        let sizeDesc = RemoteEntrySorting.sorted(
            entries,
            by: RemoteEntrySortSpec(field: .size, direction: .descending)
        )
        #expect(names(sizeDesc) == ["zdir", "big.mp3", "small.mp3"])

        let modifiedDesc = RemoteEntrySorting.sorted(
            entries,
            by: RemoteEntrySortSpec(field: .modifiedDate, direction: .descending)
        )
        #expect(names(modifiedDesc) == ["zdir", "big.mp3", "small.mp3"])
    }

    @Test("未知值（nil）恒排末尾；同值按名称 tie-break 稳定")
    func unknownValuesAndStableTieBreak() {
        let nilSizeA = makeSMBEntry("z-unknown.mp3", size: nil)
        let nilSizeB = makeSMBEntry("a-unknown.mp3", size: nil)
        let tenB = makeSMBEntry("b.mp3", size: 10)
        let tenA = makeSMBEntry("a.mp3", size: 10)
        let big = makeSMBEntry("big.mp3", size: 900)
        let entries = [nilSizeA, tenB, big, nilSizeB, tenA]

        for direction in [RemoteEntrySortDirection.ascending, .descending] {
            let sorted = RemoteEntrySorting.sorted(
                entries,
                by: RemoteEntrySortSpec(field: .size, direction: direction)
            )
            #expect(sorted.suffix(2).allSatisfy { $0.size == nil })
            // 同值 10 的并列按名称升序兜底（与 primary 方向无关）
            let tenNames = sorted.filter { $0.size == 10 }.map(\.name)
            #expect(tenNames == ["a.mp3", "b.mp3"])
        }
        // 未知值内部同 nil 也按名称稳定
        let nilOnly = RemoteEntrySorting.sorted(
            [nilSizeA, nilSizeB],
            by: RemoteEntrySortSpec(field: .size, direction: .descending)
        )
        #expect(names(nilOnly) == ["a-unknown.mp3", "z-unknown.mp3"])
    }

    @Test("共享菜单判据：SMB 能力集未入库无刮削、无入库提示；已入库与 WebDAV 同套")
    func menuPolicy() {
        let capabilities = SMBRemoteLibraryCapabilities.entry
        #expect(RemoteLibraryEntryMenuPolicy.actions(for: .unavailable, capabilities: capabilities) == [.play, .playNext])
        #expect(RemoteLibraryEntryMenuPolicy.actions(for: .indexedNotInDatabase, capabilities: capabilities) == [.play, .playNext])
        #expect(!RemoteLibraryEntryMenuPolicy.showsLibraryHint(for: .unavailable, capabilities: capabilities))
        let installed = RemoteLibraryEntryMenuPolicy.actions(for: .installed, capabilities: capabilities)
        #expect(installed == RemoteLibraryEntryMenuPolicy.actions(
            for: .installed,
            capabilities: WebDAVRemoteLibraryCapabilities.entry
        ))
        #expect(installed.contains(.editTags))
        #expect(!installed.contains(.moveToTrash))
    }
}
