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
    /// 宿主传入的「当前正在使用 / 显示的歌词」：有文本就直接进编辑器并预填。
    var currentLyrics: Lyrics?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var accentColor
    @Environment(AppServices.self) private var services
    @State private var controller = LyricsDraftController()
    @State private var didSave = false
    /// 首屏一次性预填当前歌词（防止入口页闪现 / 重复执行）
    @State private var didLoadExisting = false
    /// 识别语言选择（自动 / 手动词条；默认自动）。
    @State private var selectedLanguage: LyricGenerationLocaleOption = .auto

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
        #if os(iOS)
        // 封面毛玻璃底（统一入口；与库页面同源，玻璃未生效回落装饰底）
        .artworkGlassScreen {
            ScreenSpecificBackgroundView(screen: .library)
        }
        #endif
        .task { await loadExistingLyricsIfNeeded() }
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
        case .idle where !didLoadExisting:
            // 首屏预填未完成：不闪入口页
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

            HStack(spacing: DesignTokens.space12) {
                Text("lyrics.generate.language".localized)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer(minLength: DesignTokens.space0)
                Picker(
                    "lyrics.generate.language".localized,
                    selection: $selectedLanguage
                ) {
                    ForEach(LyricGenerationLocaleOption.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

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
            if controller.existingLyrics != nil {
                Text("lyrics.generate.editingCurrent".localized)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(
                    text: Binding(
                        get: { controller.text },
                        set: { controller.text = $0 }
                    )
                )
                .font(.body)
                #if os(iOS)
                    // iOS 外观零变化：保留原自绘底（macOS 走统一毛玻璃多行输入入口）
                    .scrollContentBackground(.hidden)
                    .padding(DesignTokens.space8)
                    .frame(minHeight: 220)
                    .background(
                        RoundedRectangle(cornerRadius: DesignTokens.radius12)
                            .fill(Color.primary.opacity(0.05))
                    )
                #else
                    .macSettingsGlassTextEditor()
                    .frame(minHeight: 220)
                #endif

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

                if controller.existingLyrics != nil {
                    VStack(alignment: .leading, spacing: DesignTokens.space2) {
                        Button("lyrics.generate.regenerate".localized) {
                            startGeneration()
                        }
                        .disabled(!LyricAlignmentFeature.isSupported)
                        if !LyricAlignmentFeature.isSupported {
                            Text("lyrics.align.error.unsupported".localized)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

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

    // MARK: - 加载

    /// 首次进入：宿主给了当前歌词且文本非空 → 直接带文本进编辑器。
    /// 文本口径：plainLyrics；trim 后为空时回退同步歌词逐行拼接。
    /// 没有当前歌词（或文本为空）→ 保持现有入口页。
    private func loadExistingLyricsIfNeeded() async {
        guard !didLoadExisting else { return }
        didLoadExisting = true
        guard let existing = currentLyrics else { return }
        let text: String
        if existing.plainLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = existing.syncedLyrics.map(\.text).joined(separator: "\n")
        } else {
            text = existing.plainLyrics
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        controller.beginEditing(text: text, existing: existing)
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
            await controller.generate(
                track: track,
                artistName: artistName,
                localeOverride: selectedLanguage.localeOverride
            )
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

// MARK: - 入口

/// 「自制歌词」入口的可见判据（纯逻辑，双端共用；单测见 `LyricsCreateEntryTests`）。
///
/// 入口三处：歌词搜索页常驻行（双端）、无歌词空态按钮（双端）、Mac 极矮面板紧凑按钮。
/// 一律只在宿主提供了回调时出现；空态还要限定「无歌词」（纯音乐 / 加载中不给自制入口）。
enum LyricsCreateEntry {
    /// 歌词搜索页常驻入口：宿主提供回调就显示——**有没有手动歌词都一样**，
    /// 因为它同时是「编辑 / 替换自制歌词」的入口。
    static func showsSearchPageEntry(hasHandler: Bool) -> Bool {
        hasHandler
    }

    /// 空态入口：仅「无歌词」态 + 宿主提供回调时显示。
    static func showsEmptyStateEntry(isNotFound: Bool, hasHandler: Bool) -> Bool {
        isNotFound && hasHandler
    }
}

/// 歌词页「胶囊按钮」视觉（毛玻璃胶囊 + 主题色描边）：回到当前行 / 自制歌词入口共用同一实现。
struct LyricsCapsuleButtonChrome: ViewModifier {
    @Environment(\.appAccentColor) private var accentColor
    /// 紧凑档（Mac 极矮面板 < 200pt）：字号与内边距降一档。
    var compact: Bool = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: compact ? DesignTokens.font12 : DesignTokens.font13, weight: .semibold))
            .padding(.horizontal, compact ? DesignTokens.space10 : DesignTokens.space16)
            .padding(.vertical, compact ? DesignTokens.space4 : DesignTokens.space8)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().stroke(accentColor.opacity(0.35), lineWidth: 1))
            .foregroundColor(accentColor)
    }
}

extension View {
    /// 歌词页胶囊按钮视觉；见 `LyricsCapsuleButtonChrome`。
    func lyricsCapsuleButtonChrome(compact: Bool = false) -> some View {
        modifier(LyricsCapsuleButtonChrome(compact: compact))
    }
}

/// 歌词搜索栏里的「自制歌词」入口（2026-12-08 方案 A：与主搜索按钮做成一对按钮组）。
/// 两端固定纯图标，不跟随动作条外观档位；尺寸/圆角与同平台主搜索按钮一致。
struct LyricsSearchCreateEntryButton: View {
    let action: () -> Void

    @Environment(\.appAccentColor) private var accentColor

    private var title: String { "lyrics.generate.action".localized }

    var body: some View {
        #if os(macOS)
            // 自绘描边淡底：视觉规则与 iOS 一致，仅尺寸/圆角/字号取 Mac 档，
            // 与相邻主搜索按钮严格同尺寸同圆角（系统 .bordered 与 .borderedProminent 高度对不齐）。
            Button(action: action) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: DesignTokens.font14, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: DesignTokens.radius8)
                            .fill(accentColor.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.radius8)
                            .strokeBorder(accentColor, lineWidth: 1)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .help(title)
            .accessibilityLabel(title)
        #else
            Button(action: action) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: DesignTokens.font15, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: DesignTokens.radius10)
                            .fill(accentColor.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.radius10)
                            .strokeBorder(accentColor, lineWidth: 1)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .help(title)
            .accessibilityLabel(title)
        #endif
    }
}

/// 「自制歌词」入口按钮（无歌词空态 / Mac 极矮面板共用同一视觉：
/// 沿用既有空态按钮的胶囊样式，不另造视觉）。
struct LyricsCreateEntryButton: View {
    let action: () -> Void
    /// 紧凑档（Mac 极矮面板 < 200pt）：字号与内边距降一档，保住 < 200 的布局高度假设。
    var compact: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.space4) {
                Image(systemName: "square.and.pencil")
                Text("lyrics.generate.action".localized)
            }
            .lyricsCapsuleButtonChrome(compact: compact)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("lyrics.generate.action".localized)
    }
}
