//
//  MacPlayerWidgetViews.swift
//  TingFiMacWidget
//
//  macOS 小组件视图（T8）：medium = 封面 + 标题/歌手 + 播放态 + 只读进度；
//  large = 再加「接下来」列表（序号 + 时长 + 剩余数量）。
//
//  视觉沿用 PlayerWidget 既有实现（同一套渐变/字体/圆角 + WidgetTheme），
//  不渲染播控按钮（macOS 不重复菜单栏播放器）。
//

import AppKit
import SwiftUI
import WidgetKit

struct MacPlayerWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: MacWidgetSnapshot
    let artwork: Data?
}

// MARK: - 入口分发

struct MacPlayerWidgetView: View {
    let entry: MacPlayerWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .systemLarge:
            MacPlayerLargeView(entry: entry)
        default:
            MacPlayerMediumView(entry: entry)
        }
    }
}

// MARK: - 共用片段

private enum MacWidgetStyle {
    static let defaultHex = WidgetTheme.defaultHex
    static let cornerRadius: CGFloat = 14

    static func background(_ themeColor: Color) -> some View {
        ZStack {
            LinearGradient(
                gradient: Gradient(colors: [themeColor.opacity(0.2), themeColor.opacity(0.05)]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Color.white.opacity(0.1)
        }
    }
}

/// 封面：只读快照里的小图；缺失回落强调色渐变占位。
private struct MacWidgetArtwork: View {
    let data: Data?
    let themeColor: Color
    let size: CGFloat

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: [themeColor.opacity(0.55), themeColor.opacity(0.2)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.28, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                )
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: MacWidgetStyle.cornerRadius))
        .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
    }
}

/// 只读进度条 + 两端时间（事件快照，widget 不逐秒刷新）。
private struct MacWidgetProgressBar: View {
    let position: Double
    let duration: Double
    let themeColor: Color

    var body: some View {
        if duration > 0 {
            VStack(spacing: 3) {
                ProgressView(value: min(max(position, 0), duration), total: duration)
                    .tint(themeColor)
                HStack {
                    Text(WidgetTimeText.text(position))
                    Spacer()
                    Text(WidgetTimeText.text(duration))
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }
}

// MARK: - Medium

struct MacPlayerMediumView: View {
    let entry: MacPlayerWidgetEntry

    private var themeColor: Color { WidgetTheme.color(hex: MacWidgetStyle.defaultHex) }

    var body: some View {
        ZStack {
            MacWidgetStyle.background(themeColor)
            if entry.snapshot.isEmpty {
                MacWidgetEmptyState(themeColor: themeColor)
            } else {
                HStack(spacing: 14) {
                    MacWidgetArtwork(data: entry.artwork, themeColor: themeColor, size: 104)
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.snapshot.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                            Text(entry.snapshot.artist)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        MacWidgetPlaybackStatus(snapshot: entry.snapshot, themeColor: themeColor)
                        MacWidgetProgressBar(
                            position: MacWidgetProgress.position(snapshot: entry.snapshot, at: entry.date),
                            duration: entry.snapshot.durationSeconds,
                            themeColor: themeColor
                        )
                    }
                }
                .padding(14)
            }
        }
        .widgetURL(URL(string: "tingfi://"))
    }
}

// MARK: - Large

struct MacPlayerLargeView: View {
    let entry: MacPlayerWidgetEntry

    private var themeColor: Color { WidgetTheme.color(hex: MacWidgetStyle.defaultHex) }

    var body: some View {
        ZStack {
            MacWidgetStyle.background(themeColor)
            if entry.snapshot.isEmpty {
                MacWidgetEmptyState(themeColor: themeColor)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        MacWidgetArtwork(data: entry.artwork, themeColor: themeColor, size: 88)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.snapshot.title)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                            Text(entry.snapshot.artist)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            if let album = entry.snapshot.album, !album.isEmpty {
                                Text(album)
                                    .font(.system(size: 10, weight: .regular))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    MacWidgetPlaybackStatus(snapshot: entry.snapshot, themeColor: themeColor)

                    MacWidgetProgressBar(
                        position: MacWidgetProgress.position(snapshot: entry.snapshot, at: entry.date),
                        duration: entry.snapshot.durationSeconds,
                        themeColor: themeColor
                    )

                    upNextSection

                    Spacer(minLength: 0)
                }
                .padding(16)
            }
        }
        .widgetURL(URL(string: "tingfi://"))
    }

    private var upNextSection: some View {
        let preview = MacWidgetQueuePreview.truncate(entry.snapshot.upNext, totalCount: entry.snapshot.upNextTotalCount)
        return VStack(alignment: .leading, spacing: 5) {
            Text("mac_widget_up_next")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            if preview.items.isEmpty {
                Text("mac_widget_queue_empty")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(Array(preview.items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(themeColor)
                            .frame(width: 12, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if let seconds = item.durationSeconds, seconds > 0 {
                            Text(WidgetTimeText.text(seconds))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if preview.remaining > 0 {
                    Text(String(format: NSLocalizedString("mac_widget_more", comment: ""), preview.remaining))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 播放态 / 空态

private struct MacWidgetPlaybackStatus: View {
    let snapshot: MacWidgetSnapshot
    let themeColor: Color

    var body: some View {
        HStack(spacing: 7) {
            if snapshot.isPlaying {
                Image(systemName: "waveform")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(themeColor)
                Text("mac_widget_now_playing")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(themeColor)
            } else {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                Text("mac_widget_paused")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
    }
}

private struct MacWidgetEmptyState: View {
    let themeColor: Color

    var body: some View {
        VStack(spacing: 8) {
            MacWidgetArtwork(data: nil, themeColor: themeColor, size: 64)
            Text("mac_widget_not_playing")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.primary)
            Text("mac_widget_open_app")
                .font(.system(size: 10, weight: .regular))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
