//
//  RemoteLibraryMenu.swift
//  TingFi
//
//  网络曲库浏览页共享菜单 UI（2026-12-23，补充 3）：
//  - 行为判据唯一入口 = RemoteLibraryEntryMenuPolicy（RemoteEntryListModel.swift）；
//  - macOS 已入库委托 MacTrackContextMenuContent（唯一曲目菜单实现，不改其项/序/文案）；
//  - SMB / WebDAV 视图只提供回调闭包与协议能力集，不再各自手写菜单项。
//

import SwiftUI

#if os(macOS)
    struct RemoteLibraryContextMenuContent: View {
        let row: RemoteLibraryRowModel
        let menu: MacTrackMenuModel
        let onShowArtist: ((Track) -> Void)?
        let onShowAlbum: ((Track) -> Void)?
        let onPlay: () -> Void
        let onPlayNext: () -> Void
        let onOpen: (() -> Void)?
        let onScrape: (() -> Void)?
        let onEditTags: (() -> Void)?

        var body: some View {
            switch row.kind {
            case .directory:
                if row.capabilities.supportsOpenMenu, let onOpen {
                    Button {
                        onOpen()
                    } label: {
                        Label(SMBStrings.openMenu, systemImage: "folder")
                    }
                }
            case .other:
                EmptyView()
            case .audio:
                audioMenu
            }
        }

        @ViewBuilder
        private var audioMenu: some View {
            if row.menuState == .installed, let track = row.track {
                MacTrackContextMenuContent(
                    track: track,
                    model: menu,
                    onPlay: onPlay,
                    onPlayNext: { _ in onPlayNext() },
                    onShowArtist: onShowArtist,
                    onShowAlbum: onShowAlbum,
                    onEditTags: onEditTags,
                    showsTrash: false
                )
            } else {
                let actions = RemoteLibraryEntryMenuPolicy.actions(
                    for: row.menuState,
                    capabilities: row.capabilities
                )
                if actions.contains(.play) {
                    Button {
                        onPlay()
                    } label: {
                        Label("play".localized, systemImage: "play.fill")
                    }
                }
                if actions.contains(.playNext) {
                    Button {
                        onPlayNext()
                    } label: {
                        Label("play_next".localized, systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                }
                if actions.contains(.scrape), let onScrape {
                    Button {
                        onScrape()
                    } label: {
                        Label(WebDAVStrings.scrapeMenu, systemImage: "sparkles")
                    }
                }
                if RemoteLibraryEntryMenuPolicy.showsLibraryHint(
                    for: row.menuState,
                    capabilities: row.capabilities
                ) {
                    Divider()
                    Text(WebDAVStrings.libraryMenuHint)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
#endif

#if os(iOS)
    struct RemoteLibraryIOSMenuContent: View {
        let row: RemoteLibraryRowModel
        let onPlay: () -> Void
        let onPlayNext: () -> Void
        let onOpen: (() -> Void)?
        let onScrape: (() -> Void)?
        let onFavorite: (() -> Void)?
        let onAddToPlaylist: (() -> Void)?

        var body: some View {
            switch row.kind {
            case .directory:
                if row.capabilities.supportsOpenMenu, let onOpen {
                    Button {
                        onOpen()
                    } label: {
                        Label(SMBStrings.openMenu, systemImage: "folder")
                    }
                }
            case .other:
                EmptyView()
            case .audio:
                audioMenu
            }
        }

        @ViewBuilder
        private var audioMenu: some View {
            let actions = RemoteLibraryEntryMenuPolicy.actions(
                for: row.menuState,
                capabilities: row.capabilities
            )
            if actions.contains(.play) {
                Button {
                    onPlay()
                } label: {
                    Label("play".localized, systemImage: "play.fill")
                }
            }
            if actions.contains(.playNext) {
                Button {
                    onPlayNext()
                } label: {
                    Label("play_next".localized, systemImage: "text.line.first.and.arrowtriangle.forward")
                }
            }
            if actions.contains(.favorite), row.track != nil, let onFavorite {
                Button {
                    onFavorite()
                } label: {
                    Label("add_to_liked_songs".localized, systemImage: "heart")
                }
            }
            if actions.contains(.addToPlaylist), row.track != nil, let onAddToPlaylist {
                Button {
                    onAddToPlaylist()
                } label: {
                    Label("add_to_playlist".localized, systemImage: "rectangle.stack.badge.plus")
                }
            }
            if actions.contains(.scrape) || actions.contains(.editTags), let onScrape {
                Button {
                    onScrape()
                } label: {
                    Label(WebDAVStrings.scrapeMenu, systemImage: "sparkles")
                }
            }
            if RemoteLibraryEntryMenuPolicy.showsLibraryHint(
                for: row.menuState,
                capabilities: row.capabilities
            ) {
                Divider()
                Text(WebDAVStrings.libraryMenuHint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
#endif
