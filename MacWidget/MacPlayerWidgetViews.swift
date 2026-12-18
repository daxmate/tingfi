//
//  MacPlayerWidgetViews.swift
//  TingFiMacWidget
//
//  macOS 小组件视图（可交互，s/m/l 三尺寸）：
//    · 播放态背景 = App 侧预渲染的封面毛玻璃底图（entry.backdrop）+ 按明暗外观取的
//      可读性 scrim；没有底图/旧快照回落中性渐变，不再用硬编码粉色主题。
//    · 小 = 封面 + 歌名/歌手 + 播放暂停（44pt 命中区）；中 = 封面 + 标题/歌手 +
//      进度（两端时间）+ 上一首/播放暂停/下一首；大 = 上区同中尺寸 + 接下来 4 首
//      （点行直接播）+ 底部「打开 TingFi」。
//    · 空态 = 中性系统材质 + 小圆角中性图标 +「未播放」+「打开 TingFi」，紧凑克制。
//    · 所有按钮用 Button(intent:)（命令经 App Group 文件队列交给主 App 执行），
//      卡片非按钮区域由 widgetURL 打开 App。
//

import AppKit
import SwiftUI
import WidgetKit

struct MacPlayerWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: MacWidgetSnapshot
    let artwork: Data?
    /// App 写侧预渲染的封面毛玻璃底图（旧快照/封面缺失时为 nil）。
    let backdrop: Data?
}

// MARK: - 配色（明暗外观可读性）

/// 渐变底图上的前景/遮罩配色：暗色外观压暗底图配白字，亮色外观提亮底图配黑字。
struct MacWidgetPalette {
    let isDark: Bool

    init(colorScheme: ColorScheme) {
        isDark = colorScheme == .dark
    }

    var primaryText: Color {
        isDark ? .white : Color.black.opacity(0.9)
    }

    var secondaryText: Color {
        isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.6)
    }

    var tertiaryText: Color {
        isDark ? Color.white.opacity(0.55) : Color.black.opacity(0.45)
    }

    /// 进度条 / 强调信息（不引入任何彩色主题）。
    var accent: Color {
        isDark ? Color.white.opacity(0.9) : Color.black.opacity(0.78)
    }

    var controlFill: Color {
        isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.62)
    }

    var controlStroke: Color {
        isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.06)
    }

    var rowFill: Color {
        isDark ? Color.white.opacity(0.1) : Color.white.opacity(0.38)
    }

    var scrimTop: Color {
        isDark ? Color.black.opacity(0.42) : Color.white.opacity(0.44)
    }

    var scrimBottom: Color {
        isDark ? Color.black.opacity(0.62) : Color.white.opacity(0.7)
    }

    /// 无底图（旧快照 / 封面缺失）时的中性渐变兜底。
    var fallbackTop: Color {
        Color(.sRGB, white: isDark ? 0.17 : 0.95, opacity: 1)
    }

    var fallbackBottom: Color {
        Color(.sRGB, white: isDark ? 0.1 : 0.87, opacity: 1)
    }
}

// MARK: - 背景

/// containerBackground 铺满整块小组件的背景：空态 = 系统材质；播放态 = 毛玻璃底图 + scrim。
struct MacWidgetBackgroundView: View {
    let entry: MacPlayerWidgetEntry
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = MacWidgetPalette(colorScheme: colorScheme)
        GeometryReader { proxy in
            ZStack {
                if entry.snapshot.isEmpty {
                    // 空态：干净的中性系统材质（随明暗外观自适应），无粉色/暗红。
                    Rectangle().fill(.regularMaterial)
                } else if let data = entry.backdrop, let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                    LinearGradient(
                        colors: [palette.scrimTop, palette.scrimBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    LinearGradient(
                        colors: [palette.fallbackTop, palette.fallbackBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

// MARK: - 入口分发

struct MacPlayerWidgetView: View {
    let entry: MacPlayerWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = MacWidgetPalette(colorScheme: colorScheme)
        Group {
            if entry.snapshot.isEmpty {
                MacWidgetEmptyState(family: family)
            } else {
                switch family {
                case .systemSmall:
                    MacPlayerSmallView(entry: entry, palette: palette)
                case .systemLarge:
                    MacPlayerLargeView(entry: entry, palette: palette)
                default:
                    MacPlayerMediumView(entry: entry, palette: palette)
                }
            }
        }
    }
}

// MARK: - 共用片段

/// 封面：快照里的小图；缺失回落中性占位（无粉色渐变）。
struct MacWidgetArtwork: View {
    let data: Data?
    let size: CGFloat
    var cornerRadius: CGFloat = 12

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.3, weight: .semibold))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)
    }
}

/// 静态进度条 + 两端时间（事件快照，widget 不逐秒刷新）。
struct MacWidgetProgressBar: View {
    let snapshot: MacWidgetSnapshot
    let date: Date
    let palette: MacWidgetPalette

    var body: some View {
        if snapshot.durationSeconds > 0 {
            let position = MacWidgetProgress.position(snapshot: snapshot, at: date)
            VStack(spacing: 3) {
                ProgressView(value: min(max(position, 0), snapshot.durationSeconds), total: snapshot.durationSeconds)
                    .progressViewStyle(.linear)
                    .tint(palette.accent)
                HStack {
                    Text(WidgetTimeText.text(position))
                    Spacer(minLength: 0)
                    Text(WidgetTimeText.text(snapshot.durationSeconds))
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(palette.tertiaryText)
                .monospacedDigit()
            }
        }
    }
}

/// 播控按钮图形：圆形半透明底 + SF Symbol；外层 44pt 命中区由调用方保证。
struct MacWidgetControlGlyph: View {
    let systemName: String
    let diameter: CGFloat
    let palette: MacWidgetPalette
    var prominent: Bool = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: diameter * 0.42, weight: .semibold))
            .foregroundStyle(palette.primaryText)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(palette.controlFill.opacity(prominent ? 1 : 0.7)))
            .overlay(Circle().stroke(palette.controlStroke, lineWidth: 0.5))
    }
}

/// 上一首 / 播放暂停 / 下一首 三按钮（中/大尺寸共用）。每个按钮 44pt 命中区。
struct MacWidgetTransportControls: View {
    let isPlaying: Bool
    let palette: MacWidgetPalette
    var glyphDiameter: CGFloat = 28

    var body: some View {
        HStack(spacing: 14) {
            Button(intent: MacWidgetPreviousTrackIntent()) {
                MacWidgetControlGlyph(systemName: "backward.fill", diameter: glyphDiameter, palette: palette)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("mac_widget_previous"))

            Button(intent: MacWidgetPlayPauseIntent()) {
                MacWidgetControlGlyph(
                    systemName: isPlaying ? "pause.fill" : "play.fill",
                    diameter: glyphDiameter,
                    palette: palette,
                    prominent: true
                )
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(isPlaying ? "mac_widget_pause" : "mac_widget_play"))

            Button(intent: MacWidgetNextTrackIntent()) {
                MacWidgetControlGlyph(systemName: "forward.fill", diameter: glyphDiameter, palette: palette)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("mac_widget_next"))
        }
    }
}

/// 上区（中尺寸整块 / 大尺寸上部复用）：封面 + 标题/歌手(专辑) + 进度 + 三播控按钮。
struct MacWidgetNowPlayingHeader: View {
    let entry: MacPlayerWidgetEntry
    let palette: MacWidgetPalette
    let artworkSize: CGFloat
    let titleLineLimit: Int
    let showsAlbum: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MacWidgetArtwork(data: entry.artwork, size: artworkSize, cornerRadius: artworkSize >= 80 ? 14 : 11)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.snapshot.title)
                    .font(.system(size: artworkSize >= 80 ? 15 : 14, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(titleLineLimit)
                    .minimumScaleFactor(0.8)
                Text(entry.snapshot.artist)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                if showsAlbum, let album = entry.snapshot.album, !album.isEmpty {
                    Text(album)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                MacWidgetProgressBar(snapshot: entry.snapshot, date: entry.date, palette: palette)
                MacWidgetTransportControls(isPlaying: entry.snapshot.isPlaying, palette: palette)
            }
        }
    }
}

// MARK: - Small

struct MacPlayerSmallView: View {
    let entry: MacPlayerWidgetEntry
    let palette: MacWidgetPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 4) {
                MacWidgetArtwork(data: entry.artwork, size: 76, cornerRadius: 12)
                Spacer(minLength: 0)
                Button(intent: MacWidgetPlayPauseIntent()) {
                    MacWidgetControlGlyph(
                        systemName: entry.snapshot.isPlaying ? "pause.fill" : "play.fill",
                        diameter: 28,
                        palette: palette,
                        prominent: true
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(entry.snapshot.isPlaying ? "mac_widget_pause" : "mac_widget_play"))
            }
            Spacer(minLength: 0)
            Text(entry.snapshot.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(entry.snapshot.artist)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Medium

struct MacPlayerMediumView: View {
    let entry: MacPlayerWidgetEntry
    let palette: MacWidgetPalette

    var body: some View {
        MacWidgetNowPlayingHeader(
            entry: entry,
            palette: palette,
            artworkSize: 96,
            titleLineLimit: 2,
            showsAlbum: false
        )
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Large

struct MacPlayerLargeView: View {
    let entry: MacPlayerWidgetEntry
    let palette: MacWidgetPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacWidgetNowPlayingHeader(
                entry: entry,
                palette: palette,
                artworkSize: 64,
                titleLineLimit: 1,
                showsAlbum: true
            )
            upNextSection
            Spacer(minLength: 0)
            openAppFooter
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var upNextSection: some View {
        let preview = MacWidgetQueuePreview.truncate(entry.snapshot.upNext, totalCount: entry.snapshot.upNextTotalCount)
        return VStack(alignment: .leading, spacing: 4) {
            Text("mac_widget_up_next")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            if preview.items.isEmpty {
                Text("mac_widget_queue_empty")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(palette.tertiaryText)
            } else {
                ForEach(Array(preview.items.enumerated()), id: \.offset) { index, item in
                    upNextRow(index: index, item: item)
                }
                if preview.remaining > 0 {
                    Text(String(format: NSLocalizedString("mac_widget_more", comment: ""), preview.remaining))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
    }

    /// 有 stableId 的行才可点（旧快照没有 stableId → 只读展示，不发空命令）。
    @ViewBuilder
    private func upNextRow(index: Int, item: MacWidgetUpNextItem) -> some View {
        let row = MacWidgetUpNextRowContent(index: index, item: item, palette: palette)
        if let stableId = item.stableId, !stableId.isEmpty {
            Button(intent: MacWidgetPlayUpNextIntent(stableId: stableId)) {
                row
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(item.title))
        } else {
            row
        }
    }

    private var openAppFooter: some View {
        Link(destination: URL(string: "tingfi://")!) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 10, weight: .semibold))
                Text("mac_widget_open_tingfi")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 「接下来」一行：序号 + 标题/歌手 + 时长。
struct MacWidgetUpNextRowContent: View {
    let index: Int
    let item: MacWidgetUpNextItem
    let palette: MacWidgetPalette

    var body: some View {
        HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.tertiaryText)
                .frame(width: 12, alignment: .trailing)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text(item.artist)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let seconds = item.durationSeconds, seconds > 0 {
                Text(WidgetTimeText.text(seconds))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(palette.rowFill)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 空态

/// 空态（未播放 / 快照为空）：紧凑克制，中性图标 +「未播放」+「打开 TingFi」。
/// 背景是系统材质（见 MacWidgetBackgroundView），不使用粉色主题或暗红渐变。
struct MacWidgetEmptyState: View {
    let family: WidgetFamily

    var body: some View {
        Group {
            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 8) {
                    iconBadge
                    Spacer(minLength: 0)
                    titleText
                    subtitleText
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 10) {
                    iconBadge
                    VStack(alignment: .leading, spacing: 2) {
                        titleText
                        subtitleText
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .padding(12)
    }

    private var iconBadge: some View {
        Image(systemName: "music.note")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    private var titleText: some View {
        Text("mac_widget_not_playing")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
    }

    private var subtitleText: some View {
        Text("mac_widget_open_tingfi")
            .font(.system(size: 10, weight: .regular))
            .foregroundStyle(.secondary)
    }
}
