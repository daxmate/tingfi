//
//  LyricsSearchContent.swift
//  TingFi
//
// target: ios-only（歌词搜索页展示层：真机 LyricsSearchView 与帮助页演示共用）
//
//  2026-12-11 从 LyricsSearchView 原样搬出：标题栏 / 双输入框 + 搜索按钮 / 手动歌词状态行 /
//  错误行 / 搜索中·无结果·结果列表三态。真机壳保留网络搜索、手动歌词读写、左滑关闭与提示气泡；
//  演示只喂 demo 候选与输入串（画布不接收点按）。
//

import SwiftUI

struct LyricsSearchContent: View {
    /// 曲目显示名（标题栏第二行）
    var trackTitle: String
    @Binding var searchTitle: String
    @Binding var searchArtist: String
    var searching: Bool
    var searched: Bool
    var searchError: String
    var results: [LyricsSearchCandidate]
    /// 正在应用的候选下标（该行显示进度并禁用整列）
    var applyingIndex: Int?
    var manualActive: Bool
    /// 手动歌词来自「自制歌词」（界面标注来源）
    var manualIsGenerated: Bool
    /// 演示用强调行（真机不传）
    var highlightedIndex: Int?
    var onClose: () -> Void
    var onSearch: () -> Void
    var onCreateLyrics: (() -> Void)?
    var onApply: (LyricsSearchCandidate, Int) -> Void
    /// 恢复自动歌词（真机清手动歌词并通知外层；演示不传）
    var onRestoreAuto: (() -> Void)?

    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            searchBar
                .padding(.horizontal, DesignTokens.space20)
                .padding(.top, DesignTokens.space8)

            if manualActive {
                manualStatusRow
                    .padding(.horizontal, DesignTokens.space20)
                    .padding(.top, DesignTokens.space12)
            }

            if !searchError.isEmpty {
                Text(searchError)
                    .font(.footnote)
                    .foregroundColor(.red)
                    .padding(.horizontal, DesignTokens.space20)
                    .padding(.top, DesignTokens.space10)
            }

            content
                .padding(.top, DesignTokens.space12)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            Button(action: onClose) {
                Image(systemName: "chevron.left")
                    .font(.system(size: DesignTokens.font17, weight: .semibold))
                    .foregroundColor(accentColor)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityLabel("lyrics_search_close".localized)

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("lyrics_search_title".localized)
                    .font(.headline)
                    .foregroundColor(.primary)
                Text(trackTitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if searching {
                ProgressView()
                    .scaleEffect(0.8)
            }
        }
        .padding(.horizontal, DesignTokens.space20)
        .padding(.top, DesignTokens.space8)
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        VStack(spacing: DesignTokens.space10) {
            HStack(spacing: DesignTokens.space10) {
                searchField(placeholder: "lyrics_search_song_title", text: $searchTitle)

                searchField(placeholder: "lyrics_search_artist", text: $searchArtist)

                // 搜索 / 自制歌词做成一对按钮组：同尺寸、同圆角、间距 8pt；
                // 与歌手输入框之间仍保持外层 10pt。
                HStack(spacing: DesignTokens.space8) {
                    Button(action: onSearch) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: DesignTokens.font15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(accentColor, in: RoundedRectangle(cornerRadius: DesignTokens.radius10))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(searching)
                    .opacity(searching ? 0.5 : 1)
                    .accessibilityLabel("lyrics_search_button".localized)

                    if let onCreateLyrics {
                        LyricsSearchCreateEntryButton(action: onCreateLyrics)
                    }
                }
            }
        }
    }

    private func searchField(placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder.localized, text: text)
            .textFieldStyle(.plain)
            .font(.subheadline)
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: DesignTokens.radius10))
            .submitLabel(.search)
            .onSubmit(onSearch)
    }

    // MARK: - Manual Status

    private var manualStatusRow: some View {
        HStack(spacing: DesignTokens.space10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: DesignTokens.font14))
                .foregroundColor(accentColor)

            Text(
                manualIsGenerated
                    ? "lyrics.generate.sourceLabel".localized
                    : "lyrics_search_manual_active".localized
            )
            .font(.footnote)
            .foregroundColor(.secondary)

            Spacer()

            Button {
                onRestoreAuto?()
            } label: {
                Text("lyrics_search_restore_auto".localized)
                    .font(.footnote.weight(.medium))
                    .foregroundColor(accentColor)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, DesignTokens.space12)
        .padding(.vertical, DesignTokens.space10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if searching && results.isEmpty {
            VStack(spacing: DesignTokens.space12) {
                Spacer()
                ProgressView()
                Text("lyrics_search_searching".localized)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
            }
        } else if searched && results.isEmpty {
            VStack(spacing: DesignTokens.space12) {
                Spacer()
                Image(systemName: "text.badge.xmark")
                    .font(.system(size: DesignTokens.font36))
                    .foregroundColor(.secondary)
                Text("lyrics_search_no_results".localized)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
            }
        } else {
            resultList
        }
    }

    private var resultList: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: DesignTokens.space10) {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, candidate in
                    resultRow(candidate, at: index)
                }
            }
            .padding(.horizontal, DesignTokens.space20)
            .padding(.bottom, DesignTokens.space24)
        }
    }

    private func resultRow(_ candidate: LyricsSearchCandidate, at index: Int) -> some View {
        Button {
            onApply(candidate, index)
        } label: {
            HStack(spacing: DesignTokens.space12) {
                // 来源标签
                LyricsSourceBadge(source: candidate.source)

                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    // 候选行是渲染出来的歌曲文本（转字形只影响显示；id/source 等取歌词用字段不动）
                    Text(DisplayScriptNormalizer.display(candidate.title))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if !candidate.artist.isEmpty {
                        Text(DisplayScriptNormalizer.display(candidate.artist))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if candidate.tlyric != nil {
                    Text("lyrics_search_translation_badge".localized)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(accentColor)
                        .padding(.horizontal, DesignTokens.space6)
                        .padding(.vertical, DesignTokens.space4)
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.radius6)
                                .stroke(accentColor.opacity(0.6), lineWidth: 1)
                        )
                        .accessibilityLabel("lyrics_search_has_translation".localized)
                }

                if applyingIndex == index {
                    ProgressView()
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.radius12)
                    .stroke(highlightedIndex == index ? accentColor.opacity(0.7) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(applyingIndex != nil)
        .opacity(applyingIndex != nil && applyingIndex != index ? 0.6 : 1)
    }
}
