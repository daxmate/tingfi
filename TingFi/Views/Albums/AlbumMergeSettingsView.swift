//
//  AlbumMergeSettingsView.swift
//  TingFi
// target: ios-only
//
//  iOS「设置 → 资料库 → 合并多碟专辑」入口（T15）：
//  列出建议合并组（成员专辑 + 曲目数 + 歧义提示），逐组确认后执行；支持撤销上一次合并。
//  识别在 MultiDiscGrouping，写库在 DatabaseManager+AlbumMerge，本文件只做展示与确认。
//

import SwiftUI

struct AlbumMergeSettingsView: View {
    @Environment(AppCoordinator.self) private var appCoordinator

    @State private var suggestions: [MultiDiscMergeSuggestion] = []
    @State private var undoRecord: AlbumMergeUndoRecord?
    @State private var pending: MultiDiscMergeSuggestion?
    @State private var showConfirm = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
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
            } else {
                ForEach(suggestions) { suggestion in
                    Section {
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

                        Button("album_merge_action".localized) {
                            pending = suggestion
                            showConfirm = true
                        }
                    } header: {
                        Text(suggestion.normalizedTitle)
                    } footer: {
                        Text("album_merge_total".localized(with: suggestion.totalTrackCount))
                    }
                }
            }

            if undoRecord != nil {
                Section {
                    Button("album_merge_undo".localized) { performUndo() }
                }
            }
        }
        .navigationTitle("album_merge_title".localized)
        .navigationBarTitleDisplayMode(.inline)
        .task { reload() }
        .alert("album_merge_confirm_title".localized, isPresented: $showConfirm, presenting: pending) { suggestion in
            Button("album_merge_action".localized, role: .destructive) { performMerge(suggestion) }
            Button(Localized.cancel, role: .cancel) {}
        } message: { suggestion in
            Text("album_merge_confirm_message".localized(with: suggestion.members.count, suggestion.totalTrackCount))
        }
    }

    private func reload() {
        suggestions = (try? appCoordinator.databaseManager.multiDiscSuggestions()) ?? []
        undoRecord = AlbumMergeUndoStore().load()
    }

    private func performMerge(_ suggestion: MultiDiscMergeSuggestion) {
        errorMessage = nil
        do {
            let record = try appCoordinator.databaseManager.mergeAlbums(
                targetAlbumId: suggestion.targetAlbumId,
                memberAlbumIds: suggestion.memberAlbumIds,
                mergedTitle: suggestion.normalizedTitle
            )
            AlbumMergeUndoStore().save(record)
            statusMessage = "album_merge_done".localized(with: record.memberAlbums.count, record.moves.count)
            NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            reload()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func performUndo() {
        guard let undoRecord else { return }
        errorMessage = nil
        do {
            try appCoordinator.databaseManager.undoAlbumMerge(undoRecord)
            AlbumMergeUndoStore().clear()
            statusMessage = "album_merge_undo_done".localized
            NotificationCenter.default.post(name: .libraryNeedsRefresh, object: nil)
            reload()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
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
