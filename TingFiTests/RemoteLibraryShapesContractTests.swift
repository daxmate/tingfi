//
//  RemoteLibraryShapesContractTests.swift
//  TingFiTests
//
//  target: ios-only
//
//  补充 3 形状守卫（2026-12-23）：网络曲库协议视图层不得再手写菜单项/直连本地菜单，
//  共享 UI 层不得出现协议分支或旧协议专属菜单判据；防「各协议各做一套」回归。
//

import Foundation
import Testing

@testable import TingFi

struct RemoteLibraryShapesContractTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func code(_ relativePath: String) throws -> String {
        let url = Self.root.appendingPathComponent(relativePath)
        let source = try String(contentsOf: url, encoding: .utf8)
        let noBlock = source.replacingOccurrences(
            of: "/\\*[\\s\\S]*?\\*/",
            with: "",
            options: .regularExpression
        )
        return noBlock.replacingOccurrences(
            of: "(?m)//.*$",
            with: "",
            options: .regularExpression
        )
    }

    @Test("协议浏览视图不得手写菜单项或直连本地曲目菜单")
    func protocolViewsUseSharedMenu() throws {
        let files = [
            "TingFi/Views/OnlineLibrary/SMBLibraryView.swift",
            "TingFi/Views/OnlineLibrary/SMBLibraryView+MacList.swift",
            "TingFi/Views/OnlineLibrary/WebDAVLibraryView.swift",
            "TingFi/Views/OnlineLibrary/WebDAVLibraryView+MacList.swift",
        ]
        let forbidden = [
            "MacTrackContextMenuContent(",
            "SMBEntryMenuPolicy",
            "WebDAVEntryMenuPolicy",
            "WebDAVEntryContextAction",
            "SMBEntryMenuAction",
            "playMenu",
            "playNextMenu",
            "favoriteMenu",
            "addToPlaylistMenu",
            "scrapeMenu",
            "openMenu",
        ]
        for file in files {
            let source = try code(file)
            for token in forbidden {
                #expect(!source.contains(token), "\(file) 不应出现协议专属菜单实现：\(token)")
            }
        }
    }

    @Test("共享 UI / 判据层不得出现协议分支或旧协议专属菜单判据")
    func sharedUILayerHasNoProtocolBranch() throws {
        let files = [
            "TingFi/Views/OnlineLibrary/RemoteEntryListModel.swift",
            "TingFi/Views/OnlineLibrary/RemoteLibraryRowViews.swift",
            "TingFi/Views/OnlineLibrary/RemoteLibraryMenu.swift",
        ]
        let forbidden = [
            "SMBEntry",
            "WebDAVEntry",
            "isSMB",
            "isWebDAV",
            "TrackSource.smb",
            "TrackSource.webdav",
            "SMBBrowserModel",
            "WebDAVBrowserModel",
        ]
        for file in files {
            let source = try code(file)
            for token in forbidden {
                #expect(!source.contains(token), "\(file) 共享层不应出现协议分支：\(token)")
            }
        }
    }
}
