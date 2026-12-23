//
//  WebDAVEntryListModelTests.swift
//  TingFiMacTests
//
//  网络曲库浏览页列表体验（2026-12-22）· 纯逻辑单测：
//  entry→stableId / 分类 / 筛选 / 排序（含 nil 稳定排序）/ 入库状态 / 右键菜单可用项。
//  TingFiMacTests 直接编译生产纯逻辑源码（无 @testable import）。
//

import Foundation
import Testing

private func makeEntry(
    _ name: String,
    isDirectory: Bool = false,
    href: String? = nil,
    size: Int64? = nil,
    modified: Date? = nil,
    contentType: String? = nil
) -> WebDAVEntry {
    WebDAVEntry(
        href: href ?? "https://nas.local/dav/\(name)",
        displayName: name,
        isDirectory: isDirectory,
        contentLength: size,
        lastModified: modified,
        contentType: contentType
    )
}

private func names(_ entries: [WebDAVEntry]) -> [String] {
    entries.map(\.displayName)
}

@Suite("WebDAV 浏览页列表纯逻辑")
struct WebDAVEntryListModelTests {
    @Test("entry → stableId 与 WebDAVLibraryIdentity.stableID(baseURL:remotePath:) 一致")
    func stableIDUsesUniqueImplementation() throws {
        let base = try WebDAVPath.normalizeBaseURL("https://nas.local:5006/dav/Music/")
        let encoded = WebDAVEntry(
            href: "https://nas.local:5006/dav/Music/%E5%91%A8%E6%9D%B0%E4%BC%A6/a%20b.mp3",
            displayName: "a b.mp3",
            isDirectory: false,
            contentLength: nil,
            lastModified: nil,
            contentType: nil
        )
        let remote = "周杰伦/a b.mp3"
        #expect(WebDAVEntryIdentity.remotePath(for: encoded, baseURL: base, currentPath: "") == remote)
        #expect(
            WebDAVEntryIdentity.stableID(for: encoded, baseURL: base, currentPath: "")
                == WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: remote)
        )

        // href 不可解析 → 回落「当前目录 + displayName」（与 WebDAVPath.remotePath 既有口径一致）
        let fallback = makeEntry("b.mp3", href: "")
        #expect(
            WebDAVEntryIdentity.remotePath(for: fallback, baseURL: base, currentPath: "Rock/Live")
                == "Rock/Live/b.mp3"
        )
        #expect(
            WebDAVEntryIdentity.stableID(for: fallback, baseURL: base, currentPath: "Rock/Live")
                == WebDAVLibraryIdentity.stableID(baseURL: base, remotePath: "Rock/Live/b.mp3")
        )
    }

    @Test("条目分类：目录（即使名叫 .mp3）不算音频；音频走扩展名白名单；其余归其它文件")
    func entryKinds() {
        #expect(makeEntry("Live.mp3", isDirectory: true).kind == .directory)
        #expect(makeEntry("a.mp3").kind == .audio)
        #expect(makeEntry("a.flac").kind == .audio)
        #expect(makeEntry("cover.jpg").kind == .other)
        #expect(makeEntry("README").kind == .other)
    }

    @Test("筛选：名称包含忽略大小写 / 类型筛选 / 组合 / 空筛选")
    func filtering() {
        let entries = [
            makeEntry("Alpha.mp3"),
            makeEntry("beta.flac"),
            makeEntry("Folder", isDirectory: true),
            makeEntry("notes.txt"),
        ]
        #expect(names(WebDAVEntryFiltering.filtered(entries, filter: WebDAVEntryFilter())) == names(entries))
        #expect(
            names(WebDAVEntryFiltering.filtered(entries, filter: WebDAVEntryFilter(nameContains: "ALP")))
                == ["Alpha.mp3"]
        )
        #expect(
            names(WebDAVEntryFiltering.filtered(entries, filter: WebDAVEntryFilter(kind: .audio)))
                == ["Alpha.mp3", "beta.flac"]
        )
        #expect(
            names(WebDAVEntryFiltering.filtered(entries, filter: WebDAVEntryFilter(kind: .directory)))
                == ["Folder"]
        )
        #expect(
            names(WebDAVEntryFiltering.filtered(entries, filter: WebDAVEntryFilter(kind: .other)))
                == ["notes.txt"]
        )
        #expect(
            names(WebDAVEntryFiltering.filtered(
                entries,
                filter: WebDAVEntryFilter(nameContains: "beta", kind: .audio)
            )) == ["beta.flac"]
        )
        #expect(
            names(WebDAVEntryFiltering.filtered(
                entries,
                filter: WebDAVEntryFilter(nameContains: "beta", kind: .directory)
            )).isEmpty
        )
        let blank = WebDAVEntryFilter(nameContains: "   ", kind: nil)
        #expect(blank.isEmpty)
        #expect(WebDAVEntryFilter(nameContains: "x", kind: nil).isEmpty == false)
    }

    @Test("排序：名称 / 大小 / 修改时间 / 类型 + 升/降序 + 目录恒优先 + nil 恒排末尾 + 同值稳定")
    func sorting() {
        let a = makeEntry("a.mp3", href: "h/a", size: 100, modified: Date(timeIntervalSince1970: 100))
        let b = makeEntry("b.mp3", href: "h/b", size: 300, modified: Date(timeIntervalSince1970: 300))
        let c = makeEntry("c.mp3", href: "h/c", size: nil, modified: nil)
        let notes = makeEntry("notes.txt", href: "h/notes", size: 50, modified: Date(timeIntervalSince1970: 150))
        let dir = makeEntry("zdir", isDirectory: true, href: "h/zdir", size: nil, modified: Date(timeIntervalSince1970: 200))
        let entries = [dir, c, b, notes, a]

        // 名称：目录恒在最先（升/降都一样），其余按名称方向
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .name, direction: .ascending)))
            == ["zdir", "a.mp3", "b.mp3", "c.mp3", "notes.txt"])
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .name, direction: .descending)))
            == ["zdir", "notes.txt", "c.mp3", "b.mp3", "a.mp3"])

        // 大小：目录恒最先；其余已知值按方向，nil 恒在末尾
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .size, direction: .ascending)))
            == ["zdir", "notes.txt", "a.mp3", "b.mp3", "c.mp3"])
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .size, direction: .descending)))
            == ["zdir", "b.mp3", "a.mp3", "notes.txt", "c.mp3"])

        // 修改时间：目录恒最先；其余 nil 恒在末尾
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .modifiedDate, direction: .ascending)))
            == ["zdir", "a.mp3", "notes.txt", "b.mp3", "c.mp3"])
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .modifiedDate, direction: .descending)))
            == ["zdir", "b.mp3", "notes.txt", "a.mp3", "c.mp3"])

        // 类型：目录恒在最前；其余按类型 rank（升序 音频→其它，降序 其它→音频），同类型按名称方向
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .type, direction: .ascending)))
            == ["zdir", "a.mp3", "b.mp3", "c.mp3", "notes.txt"])
        #expect(names(WebDAVEntrySorting.sorted(entries, by: WebDAVEntrySortSpec(field: .type, direction: .descending)))
            == ["zdir", "notes.txt", "c.mp3", "b.mp3", "a.mp3"])

        // nil spec = 保持输入顺序；先筛后排组合入口
        #expect(names(WebDAVEntrySorting.sorted(entries, by: nil)) == names(entries))
        #expect(
            names(WebDAVEntrySorting.displayed(
                entries,
                filter: WebDAVEntryFilter(nameContains: ".mp3"),
                sort: WebDAVEntrySortSpec(field: .size, direction: .descending)
            )) == ["b.mp3", "a.mp3", "c.mp3"]
        )
    }

    @Test("目录恒优先：所有字段 × 升/降序都排最前（含 size / modifiedDate 降序）")
    func directoryAlwaysFirst() {
        // 目录故意取最小 size、最早修改时间、名称排最后：非目录逻辑都会把它排到后面。
        let dir = makeEntry("zdir", isDirectory: true, href: "h/zdir", size: 1, modified: Date(timeIntervalSince1970: 1))
        let big = makeEntry("big.mp3", href: "h/big", size: 900, modified: Date(timeIntervalSince1970: 900))
        let small = makeEntry("small.mp3", href: "h/small", size: 10, modified: Date(timeIntervalSince1970: 10))
        let entries = [big, small, dir]

        for field in WebDAVEntrySortField.allCases {
            for direction in [WebDAVEntrySortDirection.ascending, .descending] {
                let sorted = WebDAVEntrySorting.sorted(
                    entries,
                    by: WebDAVEntrySortSpec(field: field, direction: direction)
                )
                #expect(sorted.first?.isDirectory == true)
                #expect(sorted.first?.displayName == "zdir")
            }
        }

        // 明确断言：降序下目录仍最先
        let sizeDesc = WebDAVEntrySorting.sorted(
            entries,
            by: WebDAVEntrySortSpec(field: .size, direction: .descending)
        )
        #expect(names(sizeDesc) == ["zdir", "big.mp3", "small.mp3"])

        let modifiedDesc = WebDAVEntrySorting.sorted(
            entries,
            by: WebDAVEntrySortSpec(field: .modifiedDate, direction: .descending)
        )
        #expect(names(modifiedDesc) == ["zdir", "big.mp3", "small.mp3"])
    }

    @Test("同值排序用 href 兜底（同 size 的名称相同也稳定）")
    func sortingTieBreakByHref() {
        let first = makeEntry("same.mp3", href: "h/2", size: 10)
        let second = makeEntry("same.mp3", href: "h/1", size: 10)
        let sorted = WebDAVEntrySorting.sorted(
            [first, second],
            by: WebDAVEntrySortSpec(field: .size, direction: .ascending)
        )
        #expect(sorted.map(\.href) == ["h/1", "h/2"])
    }

    @Test("入库状态：未启用 / 根外（含前缀边界）/ 根内未命中 / 已入库")
    func libraryMembership() {
        #expect(
            RemoteLibraryEntryMembership.state(libraryRoot: "", remotePath: "a.mp3", hasLibraryTrack: true)
                == .unavailable
        )
        #expect(
            RemoteLibraryEntryMembership.state(libraryRoot: "Music", remotePath: "Music2/a.mp3", hasLibraryTrack: true)
                == .unavailable
        )
        #expect(
            RemoteLibraryEntryMembership.state(libraryRoot: "Music", remotePath: "Other/a.mp3", hasLibraryTrack: true)
                == .unavailable
        )
        #expect(
            RemoteLibraryEntryMembership.state(libraryRoot: "Music", remotePath: "Music/a.mp3", hasLibraryTrack: false)
                == .indexedNotInDatabase
        )
        #expect(
            RemoteLibraryEntryMembership.state(libraryRoot: "Music/", remotePath: "Music/a.mp3", hasLibraryTrack: true)
                == .installed
        )
    }

    @Test("右键菜单可用项：已入库全套（无废纸篓、编辑标签=刮削）；未入库仅远端操作 + 提示")
    func menuPolicy() {
        let capabilities = WebDAVRemoteLibraryCapabilities.entry
        let installed = RemoteLibraryEntryMenuPolicy.actions(for: .installed, capabilities: capabilities)
        #expect(
            installed.isSuperset(of: [
                .play, .playNext, .radio, .favorite, .addToPlaylist,
                .lyricAlignment, .songDetail, .showArtist, .showAlbum, .editTags,
            ])
        )
        #expect(!installed.contains(.moveToTrash))
        #expect(!installed.contains(.scrape))
        #expect(RemoteLibraryEntryMenuPolicy.showsLibraryHint(for: .installed, capabilities: capabilities) == false)

        for state in [RemoteLibraryEntryState.unavailable, .indexedNotInDatabase] {
            let actions = RemoteLibraryEntryMenuPolicy.actions(for: state, capabilities: capabilities)
            #expect(actions == [.play, .playNext, .scrape])
            #expect(!actions.contains(.moveToTrash))
            #expect(!actions.contains(.editTags))
            #expect(RemoteLibraryEntryMenuPolicy.showsLibraryHint(for: state, capabilities: capabilities))
        }
    }

    @Test("时长格式：nil / 非正数留空；m:ss / h:mm:ss")
    func durationFormatting() {
        #expect(WebDAVEntryFormatting.durationText(milliseconds: nil) == nil)
        #expect(WebDAVEntryFormatting.durationText(milliseconds: 0) == nil)
        #expect(WebDAVEntryFormatting.durationText(milliseconds: 65_000) == "1:05")
        #expect(WebDAVEntryFormatting.durationText(milliseconds: 3_665_000) == "1:01:05")
    }
}
