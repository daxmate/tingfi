//
//  LyricsDraftSheet.swift
//  TingFi
//
//  自制歌词页（iOS / macOS 共用）：入口 → 生成 / 粘贴编辑 → 保存为手动歌词。
//  业务逻辑全在 `LyricsDraftController` + `LyricsDraftBuilder`，这里只做展示与转发。
//

import SwiftUI

struct LyricsDraftSheet: View {
    let track: Track
    /// 保存成功回调（宿主重取当前曲目歌词）。
    var onSaved: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var accentColor
    @Environment(AppServices.self) private var services
    @State private var controller = LyricsDraftController()
    @State private var didSave = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space16) {
            header
            content
        }
        .padding(DesignTokens.space24)
        #if os(macOS)
            .frame(minWidth: 460, minHeight: 420)
        #else
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        #endif
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            Text("lyrics.generate.title".localized)
                .font(.headline)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: DesignTokens.font17))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("lyrics.generate.cancel".localized)
        }
    }

    // MARK: - 分状态内容

    @ViewBuilder
    private var content: some View {
        switch controller.phase {
        case .idle, .selecting:
            entryView
        case .generating:
            generatingView
        case .editing:
            if didSave {
                savedView
            } else {
                editorView
            }
        case .error:
            errorView
        }
    }

    /// 首屏两个入口：从音频生成（系统不支持时置灰 + 说明）/ 粘贴或编辑。
    private var entryView: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space16) {
            Text("lyrics.generate.subtitle".localized)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: startGeneration) {
                entryCard(
                    systemImage: "waveform.badge.magnifyingglass",
                    title: "lyrics.generate.auto".localized,
                    detail: LyricAlignmentFeature.isSupported
                        ? "lyrics.generate.autoHint".localized
                        : "lyrics.align.error.unsupported".localized
                )
            }
            .buttonStyle(.plain)
            .disabled(!LyricAlignmentFeature.isSupported)
            .opacity(LyricAlignmentFeature.isSupported ? 1 : 0.55)

            Button {
                controller.beginManualEditing()
            } label: {
                entryCard(
                    systemImage: "square.and.pencil",
                    title: "lyrics.generate.paste".localized,
                    detail: nil
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: DesignTokens.space0)
        }
    }

    private func entryCard(systemImage: String, title: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.system(size: DesignTokens.font17, weight: .semibold))
                .foregroundColor(accentColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundColor(.primary)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: DesignTokens.space0)
        }
        .padding(DesignTokens.space16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .stroke(accentColor.opacity(0.25), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.radius12))
    }

    // MARK: - 生成中

    private var generatingView: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text(
                "lyrics.generate.progress".localized(
                    with: Int((controller.progress * 100).rounded())
                )
            )
            .font(.subheadline)
            .foregroundColor(.secondary)

            ProgressView(value: controller.progress)

            HStack {
                Spacer()
                Button("lyrics.generate.cancel".localized) {
                    controller.cancel()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: - 编辑

    private var editorView: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            ZStack(alignment: .topLeading) {
                TextEditor(
                    text: Binding(
                        get: { controller.text },
                        set: { controller.text = $0 }
                    )
                )
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(DesignTokens.space8)
                .frame(minHeight: 220)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.radius12)
                        .fill(Color.primary.opacity(0.05))
                )

                if controller.text.isEmpty {
                    Text("lyrics.generate.placeholder".localized)
                        .font(.body)
                        .foregroundColor(.secondary.opacity(0.6))
                        .padding(DesignTokens.space16)
                        .allowsHitTesting(false)
                }
            }

            Text(
                "lyrics.generate.charCount".localized(
                    with: controller.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                )
            )
            .font(.footnote)
            .foregroundColor(.secondary)

            if let message = controller.errorMessage {
                Text(message.localized)
                    .font(.footnote)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: DesignTokens.space12) {
                Button("lyrics.generate.cancel".localized) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("lyrics.generate.save".localized) {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    controller.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
    }

    // MARK: - 已保存

    private var savedView: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Label("lyrics.generate.savedHint".localized, systemImage: "checkmark.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundColor(accentColor)

            Text("lyrics.generate.restoreHint".localized)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("lyrics.align.close".localized) {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - 失败

    private var errorView: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text(controller.errorMessage?.localized ?? "lyrics.generate.error".localized)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: DesignTokens.space12) {
                Button("lyrics.generate.cancel".localized) {
                    controller.startSelecting()
                }
                Spacer()
                Button("lyrics.align.close".localized) {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - 动作

    private func startGeneration() {
        Task { @MainActor in
            let artistName: String? = {
                guard let artistId = track.artistId,
                      let artist = try? LibraryReads.artist(id: artistId) else {
                    return nil
                }
                return artist.name
            }()
            await controller.generate(track: track, artistName: artistName)
        }
    }

    private func save() async {
        let succeeded = await controller.save(using: services.lyricsManager, for: track)
        guard succeeded else { return }
        didSave = true
        onSaved()
        // 让用户看到「已保存为自制歌词 + 恢复自动的入口」再自动关闭。
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        dismiss()
    }
}
