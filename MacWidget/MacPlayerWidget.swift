//
//  MacPlayerWidget.swift
//  TingFiMacWidget
//
//  macOS 小组件（可交互）：正在播放 + 播控 + 接下来；支持小/中/大三尺寸。
//  数据 = App Group 容器里的 JSON 快照 + 封面 JPEG + 预渲染封面毛玻璃底图；
//  读不到 / 损坏就空态（中性系统材质），绝不崩。
//

import SwiftUI
import WidgetKit

// MARK: - Provider

struct MacPlayerWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> MacPlayerWidgetEntry {
        MacPlayerWidgetEntry(date: Date(), snapshot: .preview, artwork: nil, backdrop: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (MacPlayerWidgetEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MacPlayerWidgetEntry>) -> Void) {
        let entry = loadEntry()
        // 播放中 60s 重算一次进度；空闲 30min 再看一眼（真正的刷新由 App 写盘 / 命令执行后 reload）。
        let refresh: TimeInterval = entry.snapshot.isPlaying ? 60 : 1800
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(refresh))))
    }

    /// 容器读不到 / 快照损坏 / 解析失败 → 空态，绝不崩。
    private func loadEntry() -> MacPlayerWidgetEntry {
        let now = Date()
        guard let store = MacWidgetStore.resolve(),
              let snapshot = store.loadSnapshot() else {
            return MacPlayerWidgetEntry(date: now, snapshot: .empty, artwork: nil, backdrop: nil)
        }
        let artwork = snapshot.artworkFileName == nil ? nil : store.loadArtworkData()
        let backdrop = snapshot.backdropFileName == nil ? nil : store.loadBackdropData()
        return MacPlayerWidgetEntry(date: now, snapshot: snapshot, artwork: artwork, backdrop: backdrop)
    }
}

// MARK: - Widget

struct MacPlayerWidget: Widget {
    let kind: String = MacWidgetKind.player

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MacPlayerWidgetProvider()) { entry in
            MacPlayerWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    // 空态 = 系统中性材质；播放态 = 封面毛玻璃底图 + 明暗 scrim（见 MacWidgetBackgroundView）。
                    MacWidgetBackgroundView(entry: entry)
                }
                .widgetURL(URL(string: "tingfi://"))
        }
        .configurationDisplayName("mac_widget_display_name")
        .description("mac_widget_description")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

// MARK: - 预览快照

extension MacWidgetSnapshot {
    static let preview = MacWidgetSnapshot(
        trackId: "preview",
        title: "Song Title",
        artist: "Artist Name",
        album: "Album Name",
        durationSeconds: 245,
        positionSeconds: 72,
        isPlaying: true,
        updatedAt: Date(),
        artworkFileName: nil,
        backdropFileName: nil,
        upNext: [
            MacWidgetUpNextItem(title: "Next Song", artist: "Artist", durationSeconds: 201, stableId: "preview-next-1"),
            MacWidgetUpNextItem(title: "Another Song", artist: "Artist", durationSeconds: 188, stableId: "preview-next-2"),
        ],
        upNextTotalCount: 2
    )
}
