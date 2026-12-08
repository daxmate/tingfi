//
//  MacMenuBarNowPlayingView.swift
//  TingFi
//
//  菜单栏常驻播放面板（2026-12-08 D1，TingFiMac target only）。
//
//  范围（用户 2026-12-08 定）：当前曲名 + 艺人、播放/暂停、上一首、下一首。
//  **明确不做**：音量条、窗口快速开关、进度条 —— 这些留在主窗 / 播放菜单。
//
//  口径：
//  - 视图层不得直连单例（棘轮 `ViewSharedSingletonContractTests`）：引擎由
//    `TingFiMacApp` 的 `MenuBarExtra` 场景根以 `.environment(PlayerEngine.shared)` 注入，
//    本文件只读 `@Environment`。
//  - 动作全部转调引擎既有入口（`togglePlayPause` / `nextTrack` / `previousTrack`），
//    本文件不写播放逻辑；异步切歌与主窗播放条同款 `Task { await … }`。
//  - 艺人名走 `LibraryReads`（视图层只读查询的唯一入口），在 `.task(id:)` 里解析 ——
//    面板出现 / 切歌时各查一次，不在 `body` 里读数据库。
//  - 文案全部复用既有本地化 key（未新造 key）：`not_playing` 作空态标题，
//    三个按钮的 tooltip / 朗读标签复用 `shortcut_play_pause` / `shortcut_prev_track` /
//    `shortcut_next_track`（各语种 lproj 均已存在）。
//

import SwiftUI

struct MacMenuBarNowPlayingView: View {
    @Environment(PlayerEngine.self) private var player

    /// 当前曲目的艺人展示名（异步解析；切歌时由 `.task(id:)` 重查）
    @State private var artistName: String?

    /// 面板固定宽度：菜单栏浮窗按内容自适应，定值可避免切歌时标题区左右抖
    private static let panelWidth: CGFloat = 260

    /// 真实播放曲目（nil = 未在播放）
    private var track: Track? { player.currentTrack }

    /// 无曲目时按钮不可点（引擎入口对空队列本身也安全，这里只是给出明确可读性）
    private var hasTrack: Bool { track != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            trackSection
            controlSection
        }
        .padding(DesignTokens.space16)
        .frame(width: Self.panelWidth, alignment: .leading)
        .task(id: player.currentTrack?.stableId) {
            artistName = Self.resolveArtistName(for: player.currentTrack)
        }
    }

    // MARK: - 曲名 / 艺人

    private var trackSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            Text(track?.displayTitle ?? "not_playing".localized)
                .font(.system(size: DesignTokens.font14, weight: .medium))
                .lineLimit(1)
            if let artistName, !artistName.isEmpty {
                Text(artistName)
                    .font(.system(size: DesignTokens.font12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 上一首 / 播放暂停 / 下一首

    private var controlSection: some View {
        HStack(spacing: DesignTokens.space20) {
            Button {
                Task { await player.previousTrack(autoplay: true) }
            } label: {
                Image(systemName: "backward.fill")
            }
            .disabled(!hasTrack)
            .help("shortcut_prev_track".localized)
            .accessibilityLabel("shortcut_prev_track".localized)

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(minWidth: DesignTokens.font14)
            }
            .disabled(!hasTrack)
            .help("shortcut_play_pause".localized)
            .accessibilityLabel("shortcut_play_pause".localized)

            Button {
                Task { await player.nextTrack(autoplay: true) }
            } label: {
                Image(systemName: "forward.fill")
            }
            .disabled(!hasTrack)
            .help("shortcut_next_track".localized)
            .accessibilityLabel("shortcut_next_track".localized)
        }
        .buttonStyle(.borderless)
    }

    // MARK: - 艺人名解析

    /// 与主窗播放页同一入口（`MacLibraryView.resolveArtistName`）：
    /// 优先按曲目 stableId 的关联取显示名，回退 `artistId`。
    private static func resolveArtistName(for track: Track?) -> String? {
        guard let track else { return nil }
        return try? LibraryReads.artistDisplayName(
            forTrackStableId: track.stableId,
            fallbackArtistId: track.artistId
        )
    }
}
