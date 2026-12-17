//
//  AlbumCoverSearchSheet.swift
//  TingFi
//
//  专辑封面搜索（T15）：按专辑名 + 艺人向 MusicBrainz / Discogs 查候选封面，
//  缩略图网格里选一张，写入走 TagWriterService（唯一实现）。
//
//  iOS / macOS 共用本视图（AsyncImage 跨端）；只做展示与选择，查询与写入在
//  AlbumCoverSearchService，下载与格式校验走 ScrapeCoverLoader（唯一入口）。
//

import SwiftUI

struct AlbumCoverSearchSheet: View {
    let albumTitle: String
    let artistName: String
    let tracks: [Track]

    @Environment(\.dismiss) private var dismiss

    @State private var outcome = AlbumCoverSearchOutcome()
    @State private var isLoading = true
    @State private var selected: AlbumCoverCandidate?
    @State private var applying = false
    @State private var progressDone = 0
    @State private var progressTotal = 0
    @State private var report: AlbumCoverApplyReport?
    @State private var applyFailed = false

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: DesignTokens.space8)]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space16) {
            header

            if let report {
                resultBanner(report)
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            footer
        }
        .padding(DesignTokens.space20)
        #if os(macOS)
            .frame(minWidth: 560, minHeight: 460)
        #endif
        #if os(iOS)
        // 封面毛玻璃底（统一入口；与库页面同源，玻璃未生效回落装饰底）
        .artworkGlassScreen {
            ScreenSpecificBackgroundView(screen: .albumDetail)
        }
        #endif
        .task { await search() }
        .alert("album_cover_apply_failed".localized, isPresented: $applyFailed) {
            Button(Localized.ok, role: .cancel) {}
        }
    }

    // MARK: - 分区

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space8) {
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                Text(albumTitle)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                if !artistName.isEmpty {
                    Text(artistName)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button("close".localized) { dismiss() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            centeredHint("album_cover_searching".localized, systemImage: "magnifyingglass")
        } else if outcome.candidates.isEmpty {
            if outcome.hadError {
                centeredHint("album_cover_error".localized, systemImage: "wifi.exclamationmark")
            } else {
                centeredHint("album_cover_empty".localized, systemImage: "photo.on.rectangle")
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: DesignTokens.space12) {
                    ForEach(outcome.candidates) { candidate in
                        candidateCell(candidate)
                    }
                }
                .padding(.bottom, DesignTokens.space8)
            }
        }
    }

    private func candidateCell(_ candidate: AlbumCoverCandidate) -> some View {
        Button {
            selected = candidate
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                AsyncImage(url: candidate.thumbnailURL) { phase in
                    switch phase {
                    case let .success(image):
                        image.resizable().scaledToFill()
                    case .failure:
                        Image(systemName: "photo")
                            .foregroundColor(.secondary)
                    default:
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .background(Color.gray.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius8))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.radius8)
                        .strokeBorder(
                            selected == candidate ? Color.accentColor : Color.clear,
                            lineWidth: DesignTokens.space2
                        )
                }

                Text(candidate.source.displayName)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(candidate.source.displayName)
    }

    private var footer: some View {
        HStack(spacing: DesignTokens.space12) {
            if !outcome.discogsConfigured {
                Text("album_cover_discogs_unavailable".localized)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if applying {
                Text("album_cover_applying".localized(with: progressDone, progressTotal))
                    .font(.caption)
                    .foregroundColor(.secondary)
                ProgressView()
                    .controlSize(.small)
            } else if let selected {
                Button("album_cover_apply".localized) {
                    apply(selected)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func resultBanner(_ report: AlbumCoverApplyReport) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            Text("album_cover_applied".localized(with: report.written))
                .font(.callout)
            if report.skippedUnsupported > 0 {
                Text("album_cover_skipped".localized(with: report.skippedUnsupported))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if report.failed > 0 {
                Text("album_cover_failed_count".localized(with: report.failed))
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }

    private func centeredHint(_ text: String, systemImage: String) -> some View {
        VStack(spacing: DesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.system(size: DesignTokens.font36))
                .foregroundColor(.secondary)
            Text(text)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 动作

    private func search() async {
        isLoading = true
        outcome = await AlbumCoverSearchService.search(title: albumTitle, artist: artistName)
        isLoading = false
    }

    private func apply(_ candidate: AlbumCoverCandidate) {
        guard !applying else { return }
        applying = true
        report = nil
        progressDone = 0
        progressTotal = tracks.count
        Task {
            guard let data = await ScrapeCoverLoader.loadCoverData(from: candidate.imageURL) else {
                applying = false
                applyFailed = true
                return
            }
            let result = await AlbumCoverSearchService.applyCover(data: data, to: tracks) { done, total in
                progressDone = done
                progressTotal = total
            }
            report = result
            applying = false
        }
    }
}
