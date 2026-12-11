//
//  MacAlbumMergeSheet.swift
//  TingFi
//
//  多碟合并确认 sheet（T15）：列出建议合并组（成员专辑 + 曲目数 + 碟号 + 歧义提示），
//  用户逐组确认后执行；执行后可「撤销上一次合并」。
//
//  识别在 MultiDiscGrouping，写库在 DatabaseManager+AlbumMerge，本文件只做展示与确认。
//

import SwiftUI

struct MacAlbumMergeSheet: View {
    let initialSuggestions: [MultiDiscMergeSuggestion]
    let onChanged: () -> Void

    @Environment(AppCoordinator.self) private var appCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var suggestions: [MultiDiscMergeSuggestion] = []
    @State private var confirmTarget: MultiDiscMergeSuggestion?
    @State private var showConfirm = false
    @State private var busy = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var undoRecord: AlbumMergeUndoRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            header

            if let statusMessage {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundColor(.green)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundColor(.red)
            }

            if suggestions.isEmpty {
                Text("album_merge_none".localized)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(suggestions) { suggestion in
                    suggestionRow(suggestion)
                }
                .macSheetGlassListBackground()
            }

            footer
        }
        .padding()
        .frame(minWidth: 560, minHeight: 420)
        .macSheetGlass()
        .onAppear {
            suggestions = initialSuggestions.isEmpty ? reloadSuggestions() : initialSuggestions
            undoRecord = AlbumMergeUndoStore().load()
        }
        .alert("album_merge_confirm_title".localized, isPresented: $showConfirm, presenting: confirmTarget) { suggestion in
            Button("album_merge_action".localized, role: .destructive) { performMerge(suggestion) }
            Button(Localized.cancel, role: .cancel) {}
        } message: { suggestion in
            Text("album_merge_confirm_message".localized(with: suggestion.members.count, suggestion.totalTrackCount))
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("album_merge_title".localized)
                    .font(.title3.weight(.semibold))
                Text("album_merge_description".localized)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            MacActionButton(title: "close".localized, systemImage: "xmark") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private func suggestionRow(_ suggestion: MultiDiscMergeSuggestion) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            HStack {
                Text(suggestion.normalizedTitle)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text("album_merge_total".localized(with: suggestion.totalTrackCount))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            ForEach(suggestion.members) { member in
                HStack(spacing: DesignTokens.space8) {
                    Text(member.discNumber.map { "disc_number".localized(with: $0) } ?? "album_merge_no_disc".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 56, alignment: .leading)
                    Text(member.title)
                        .lineLimit(1)
                    Spacer()
                    Text("album_merge_tracks".localized(with: member.trackCount))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            ForEach(Array(ambiguityTexts(for: suggestion).enumerated()), id: \.offset) { _, text in
                Label(text, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.orange)
            }

            HStack {
                Spacer()
                Button("album_merge_action".localized) {
                    confirmTarget = suggestion
                    showConfirm = true
                }
                .disabled(busy)
            }
        }
        .padding(.vertical, DesignTokens.space4)
    }

    private var footer: some View {
        HStack(spacing: DesignTokens.space12) {
            if busy {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
            if undoRecord != nil {
                Button("album_merge_undo".localized) { performUndo() }
                    .disabled(busy)
            }
        }
    }

    // MARK: - 动作

    private func reloadSuggestions() -> [MultiDiscMergeSuggestion] {
        (try? appCoordinator.databaseManager.multiDiscSuggestions()) ?? []
    }

    private func performMerge(_ suggestion: MultiDiscMergeSuggestion) {
        busy = true
        errorMessage = nil
        do {
            let record = try appCoordinator.databaseManager.mergeAlbums(
                targetAlbumId: suggestion.targetAlbumId,
                memberAlbumIds: suggestion.memberAlbumIds,
                mergedTitle: suggestion.normalizedTitle
            )
            AlbumMergeUndoStore().save(record)
            undoRecord = record
            statusMessage = "album_merge_done".localized(with: record.memberAlbums.count, record.moves.count)
            suggestions = reloadSuggestions()
            NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            onChanged()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        busy = false
    }

    private func performUndo() {
        guard let undoRecord else { return }
        busy = true
        errorMessage = nil
        do {
            try appCoordinator.databaseManager.undoAlbumMerge(undoRecord)
            AlbumMergeUndoStore().clear()
            self.undoRecord = nil
            statusMessage = "album_merge_undo_done".localized
            suggestions = reloadSuggestions()
            NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            onChanged()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        busy = false
    }

    private func ambiguityTexts(for suggestion: MultiDiscMergeSuggestion) -> [String] {
        suggestion.ambiguities.map { ambiguity in
            switch ambiguity {
            case let .existingAlbumConflict(title):
                return "album_merge_conflict".localized(with: title)
            case let .duplicateDiscNumber(disc):
                return "album_merge_duplicate_disc".localized(with: disc)
            }
        }
    }
}
