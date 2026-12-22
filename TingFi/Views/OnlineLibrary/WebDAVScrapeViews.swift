//
//  WebDAVScrapeViews.swift
//  TingFi
//
//  网络曲库 · 刮削写回 UI（2026-12-22）：单曲候选选择 sheet + 整批进度/结果 sheet。
//
//  - 单曲：搜索候选（按设置源顺序分组展示）→ 选定候选 → 写标签并写回服务器 → 刷新目录。
//  - 整批：当前目录音频顺序处理；进度（done/total/当前文件）+ 可取消 + 结果摘要；
//    是否可用沿用批量刮削设置开关 scrapingBatchEnabled（不新造开关）。
//  - 所有文案走 WebDAVStrings（不硬编码中文）；视图不直连 .shared。
//

import SwiftUI

// MARK: - 单曲候选选择 sheet

struct WebDAVScrapeSheet: View {
    let model: WebDAVBrowserModel
    let entry: WebDAVEntry

    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .searching

    private enum Phase {
        case searching
        case candidates(WebDAVScrapeSearchResult)
        case writing
        case done
        case failed(String)
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Divider()
            content
        }
        #if os(macOS)
        .frame(width: 480, height: 520)
        #endif
        .task { await search() }
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space10) {
            Image(systemName: "sparkles")
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(WebDAVStrings.scrapeTitle)
                    .font(.headline)
                Text(entry.displayName)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button(WebDAVStrings.cancel) { dismiss() }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space12)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .searching:
            statusPane {
                ProgressView()
                Text(WebDAVStrings.scrapeSearching)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        case .candidates(let result):
            candidateList(result)
        case .writing:
            statusPane {
                ProgressView()
                Text(WebDAVStrings.scrapeWriting)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        case .done:
            statusPane {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text(WebDAVStrings.scrapeDone)
                    .font(.callout)
            }
        case .failed(let message):
            statusPane {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func statusPane<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: DesignTokens.space10) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(DesignTokens.space24)
    }

    private func candidateList(_ result: WebDAVScrapeSearchResult) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DesignTokens.space12) {
                if result.orderedCandidates.isEmpty {
                    Text(WebDAVStrings.scrapeNoCandidates)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DesignTokens.space24)
                }
                ForEach(result.sourceOrder, id: \.self) { source in
                    let candidates = result.candidatesBySource[source] ?? []
                    if !candidates.isEmpty {
                        VStack(alignment: .leading, spacing: DesignTokens.space6) {
                            HStack(spacing: DesignTokens.space4) {
                                Image(systemName: source.iconName)
                                    .font(.caption2)
                                Text(source.localizationKey.localized)
                                    .font(.caption)
                                    .fontWeight(.semibold)
                            }
                            .foregroundColor(.accentColor)
                            ForEach(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                                Button {
                                    Task { await pick(candidate, result: result) }
                                } label: {
                                    WebDAVScrapeCandidateRow(candidate: candidate)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(DesignTokens.space12)
        }
    }

    private func search() async {
        do {
            let result = try await model.scrapeCandidates(for: entry)
            if Task.isCancelled { return }
            phase = .candidates(result)
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(errorText(error))
        }
    }

    private func pick(_ candidate: ScrapeCandidate, result: WebDAVScrapeSearchResult) async {
        phase = .writing
        do {
            _ = try await model.writeScraped(candidate: candidate, searchResult: result)
            phase = .done
            await model.reload()
            dismiss()
        } catch is CancellationError {
            dismiss()
        } catch {
            phase = .failed(errorText(error))
        }
    }

    private func errorText(_ error: any Error) -> String {
        if error is WebDAVScrapeError {
            return WebDAVStrings.scrapeFailed
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return WebDAVStrings.message(for: WebDAVErrorPresentation.messageKey(for: error))
    }
}

// MARK: - 候选行

struct WebDAVScrapeCandidateRow: View {
    let candidate: ScrapeCandidate

    var body: some View {
        HStack(spacing: DesignTokens.space10) {
            cover
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(candidate.title.map(DisplayScriptNormalizer.display) ?? "")
                    .font(.callout)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: DesignTokens.space6)
            Text(ScrapeSource(rawValue: candidate.source)?.localizationKey.localized ?? candidate.source)
                .font(.system(size: DesignTokens.font9))
                .foregroundColor(.secondary)
                .padding(.horizontal, DesignTokens.space4)
                .padding(.vertical, DesignTokens.space2)
                .background(Color.gray.opacity(0.15), in: Capsule())
                .lineLimit(1)
        }
        .padding(.vertical, DesignTokens.space6)
        .padding(.horizontal, DesignTokens.space8)
        .background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: DesignTokens.radius8))
        .contentShape(Rectangle())
    }

    private var cover: some View {
        Group {
            if let coverURL = candidate.coverURL {
                AsyncImage(url: coverURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: DesignTokens.space32, height: DesignTokens.space32)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius6))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: DesignTokens.radius6)
            .fill(Color.gray.opacity(0.15))
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: DesignTokens.font13))
                    .foregroundColor(.secondary)
            }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let artist = candidate.artist, !artist.isEmpty { parts.append(DisplayScriptNormalizer.display(artist)) }
        if let album = candidate.album, !album.isEmpty { parts.append(DisplayScriptNormalizer.display(album)) }
        if let year = candidate.year { parts.append(String(year)) }
        if let genre = candidate.genre, !genre.isEmpty { parts.append(DisplayScriptNormalizer.display(genre)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 整批进度 / 结果 sheet

struct WebDAVScrapeBatchSheet: View {
    let model: WebDAVBrowserModel

    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .running
    @State private var done = 0
    @State private var total = 0
    @State private var currentFileName = ""
    @State private var results: [WebDAVScrapeBatchResult] = []
    @State private var runTask: Task<Void, Never>?

    private enum Phase {
        case running
        case finished
        case failed(String)
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Divider()
            content
        }
        #if os(macOS)
        .frame(width: 520, height: 480)
        #endif
        .onAppear { startIfNeeded() }
        .onDisappear { runTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space10) {
            Image(systemName: "sparkles")
                .foregroundColor(.accentColor)
            Text(WebDAVStrings.scrapeBatch)
                .font(.headline)
            Spacer()
            if case .running = phase {
                Button(WebDAVStrings.cancel) { cancel() }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                Button(WebDAVStrings.scrapeDone) { dismiss() }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space12)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .running:
            VStack(alignment: .leading, spacing: DesignTokens.space10) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text("\(done) / \(total)")
                    .font(.callout)
                    .foregroundColor(.secondary)
                if !currentFileName.isEmpty {
                    Text(currentFileName)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }
            .padding(DesignTokens.space16)
        case .finished:
            finishedContent
        case .failed(let message):
            VStack(spacing: DesignTokens.space10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(DesignTokens.space24)
        }
    }

    private var finishedContent: some View {
        let written = results.filter { $0.status == "written" }.count
        let skipped = results.filter { $0.status == "skipped" }.count
        let failed = results.filter { $0.status == "failed" }.count
        return VStack(alignment: .leading, spacing: DesignTokens.space10) {
            Text(WebDAVStrings.scrapeBatchSummary(written: written, skipped: skipped, failed: failed))
                .font(.callout)
                .fontWeight(.medium)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DesignTokens.space6) {
                    ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                        batchResultRow(result)
                    }
                }
            }
        }
        .padding(DesignTokens.space16)
    }

    private func batchResultRow(_ result: WebDAVScrapeBatchResult) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space8) {
            Image(systemName: statusIcon(result.status))
                .foregroundColor(statusColor(result.status))
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(URL(fileURLWithPath: result.finalRemotePath ?? result.originalRemotePath).lastPathComponent)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !result.reason.isEmpty {
                    Text(result.reason)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func statusIcon(_ status: String) -> String {
        switch status {
        case "written": return "checkmark.circle.fill"
        case "skipped": return "minus.circle"
        default: return "xmark.circle.fill"
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "written": return .green
        case "skipped": return .secondary
        default: return .red
        }
    }

    private func startIfNeeded() {
        guard runTask == nil else { return }
        runTask = Task { await run() }
    }

    private func run() async {
        do {
            let batchResults = try await model.scrapeBatch { progress in
                done = progress.done
                total = progress.total
                currentFileName = progress.currentFileName
            }
            if Task.isCancelled { return }
            results = batchResults
            phase = .finished
            await model.reload()
        } catch is CancellationError {
            return
        } catch {
            if let localized = error as? LocalizedError, let description = localized.errorDescription {
                phase = .failed(description)
            } else {
                phase = .failed(WebDAVStrings.message(for: WebDAVErrorPresentation.messageKey(for: error)))
            }
        }
    }

    private func cancel() {
        runTask?.cancel()
        runTask = nil
        dismiss()
    }
}
