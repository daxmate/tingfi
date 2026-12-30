//
//  MacLyricTimingAdjustBar.swift
//  TingFi
//
//  macOS 歌词面板的「调整态」（T3.1）：右键菜单进入 → 面板底部浮条（本行 / 整首 + 数值 +
//  ± 微调 + 试听 + 完成），目标行可直接按住竖向拖动。
//
//  与 iOS 的分工一致：偏移换算 / 预览解算全在 LyricTimingAdjustment（纯逻辑），
//  播放控制走 MacLyricsView 的可选闭包（由 MacPlayerView 注入），本文件不连 PlayerEngine。
//  ⚠️ 闭包参数一律是**歌词轴**时间（= currentTime − lyricOffset）。
//
// target: mac-only（与 MacLyricsView 同一个 TingFiMac target）
//

import AppKit
import SwiftUI

// MARK: - 拖动

/// 调整态下的鼠标竖向拖动（上拖提前 / 下拖延后）。只在目标行启用，不抢面板滚动。
struct MacLyricTimingDragModifier: ViewModifier {
    let isEnabled: Bool
    let onDrag: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in onDrag(value.translation.height) }
                    .onEnded { value in onEnd(value.translation.height) }
            )
        } else {
            content
        }
    }
}

// MARK: - 调整条

/// 歌词面板底部浮条：分段范围 + 当前值 + ± 微调 + 试听 + 完成。
struct MacLyricTimingAdjustBar: View {
    @Environment(\.appAccentColor) private var appAccentColor

    let scope: LyricAdjustScope
    let valueText: String
    let showsAudition: Bool
    let isAuditioning: Bool
    let onScopeChange: (LyricAdjustScope) -> Void
    let onNudge: (TimeInterval) -> Void
    let onReset: () -> Void
    let onToggleAudition: () -> Void
    let onDone: () -> Void

    private var scopeBinding: Binding<LyricAdjustScope> {
        Binding(get: { scope }, set: { onScopeChange($0) })
    }

    var body: some View {
        // 窄栏（右栏约 320-360pt）放不下单行：ViewThatFits 退回「分段+数值 / 微调 / 提示」三行，
        // 所有按钮 fixedSize + lineLimit(1)，数字与「归零」不再被挤到折行。
        ViewThatFits(in: .horizontal) {
            singleRow
            compactRows
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space8)
    }

    private var singleRow: some View {
        HStack(spacing: DesignTokens.space12) {
            scopePicker
            valueLabel
            nudgeGroup
            hintText
            Spacer(minLength: DesignTokens.space8)
            auditionButton
            doneButton
        }
    }

    private var compactRows: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space6) {
            HStack(spacing: DesignTokens.space8) {
                scopePicker
                valueLabel
                Spacer(minLength: DesignTokens.space8)
                doneButton
            }
            HStack(spacing: DesignTokens.space8) {
                nudgeGroup
                Spacer(minLength: DesignTokens.space8)
                auditionButton
            }
            hintText
        }
    }

    private var scopePicker: some View {
        Picker("lyrics_offset_song", selection: scopeBinding) {
            ForEach(LyricAdjustScope.allCases, id: \.rawValue) { item in
                Text(item.titleKey.localized).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 150)
    }

    private var valueLabel: some View {
        Text(valueText)
            .font(.system(size: DesignTokens.font14, weight: .semibold))
            .foregroundStyle(appAccentColor)
            .monospacedDigit()
            .lineLimit(1)
            .frame(minWidth: 58, alignment: .trailing)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var nudgeGroup: some View {
        HStack(spacing: DesignTokens.space12) {
            nudgeButton("-0.5", delta: -0.5)
            nudgeButton("-0.1", delta: -0.1)
            Button(Localized.lyricsOffsetReset, action: onReset)
                .buttonStyle(.borderless)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            nudgeButton("+0.1", delta: 0.1)
            nudgeButton("+0.5", delta: 0.5)
        }
    }

    private var hintText: some View {
        Text("lyrics_adjust_hint".localized)
            .font(.system(size: DesignTokens.font12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var auditionButton: some View {
        if showsAudition {
            Button(action: onToggleAudition) {
                Image(systemName: isAuditioning ? "stop.fill" : "play.fill")
                    .font(.system(size: DesignTokens.font12, weight: .semibold))
                    .foregroundStyle(isAuditioning ? appAccentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .help("lyrics_adjust_audition".localized)
        }
    }

    private var doneButton: some View {
        Button("lyrics_adjust_done".localized, action: onDone)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func nudgeButton(_ title: String, delta: TimeInterval) -> some View {
        Button(title) { onNudge(delta) }
            .buttonStyle(.borderless)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 调整态逻辑

extension MacLyricsView {
    /// 底部调整条（仅调整态显示）。
    @ViewBuilder
    var adjustBar: some View {
        if adjustTargetIndex != nil {
            MacLyricTimingAdjustBar(
                scope: adjustScope,
                valueText: adjustValueText,
                showsAudition: adjustScope == .line,
                isAuditioning: auditionRange != nil,
                onScopeChange: { scope in
                    stopAudition()
                    adjustScope = scope
                    adjustPreviewDelta = 0
                },
                onNudge: { nudgeAdjust(by: $0) },
                onReset: { resetAdjust() },
                onToggleAudition: { toggleAudition() },
                onDone: { finishAdjust() }
            )
        }
    }

    /// 当前目标行的已提交偏移（本行 = 该行偏移；整首 = 该曲整首偏移）。
    var adjustCommittedValue: TimeInterval {
        guard let trackKey else { return 0 }
        switch adjustScope {
        case .line:
            guard let index = adjustTargetIndex else { return 0 }
            let keys = lineOffsetStore.lineKeys(for: lyrics?.syncedLyrics ?? [])
            guard keys.indices.contains(index) else { return 0 }
            return lineOffsetStore.offset(trackKey: trackKey, line: keys[index])
        case .song:
            return songOffsetStore.offset(trackKey: trackKey)
        }
    }

    /// 调整条数值 = 已提交值 + 拖动预览值（整首范围按「只套逐行偏移」的基线夹紧）。
    var adjustValueText: String {
        switch adjustScope {
        case .line:
            return LyricLineOffsetResolution.formatted(
                LyricTimingAdjustment.combined(committed: adjustCommittedValue, preview: adjustPreviewDelta)
            )
        case .song:
            return LyricSongOffsetResolution.formatted(
                LyricTimingAdjustment.committedSongOffset(
                    base: adjustCommittedValue,
                    delta: adjustPreviewDelta,
                    lineAdjustedLines: adjustLineAdjustedLines
                )
            )
        }
    }

    /// 只套逐行偏移的行（整首偏移的夹紧基线；不能传 adjustedSyncedLyrics）。
    var adjustLineAdjustedLines: [LyricsLine] {
        guard let trackKey else { return lyrics?.syncedLyrics ?? [] }
        return lineOffsetStore.adjustedLines(lyrics?.syncedLyrics ?? [], trackKey: trackKey)
    }

    /// 渲染用行数组（套上已提交两层偏移 + 本次预览）。
    func adjustDisplayLines(_ base: [LyricsLine]) -> [LyricsLine] {
        guard adjustTargetIndex != nil, let trackKey else { return base }
        return LyricTimingAdjustment.previewLines(
            lines: lyrics?.syncedLyrics ?? [],
            lineOffsets: lineOffsetStore.offsets(trackKey: trackKey),
            songOffset: songOffsetStore.offset(trackKey: trackKey),
            scope: adjustScope,
            targetIndex: adjustTargetIndex ?? 0,
            previewDelta: adjustPreviewDelta
        )
    }

    // MARK: 进入 / 退出

    /// 右键菜单进入：暂停（原来在播才续播）、切到指定范围。
    func beginAdjust(index: Int, scope: LyricAdjustScope) {
        guard trackKey != nil, !isStaticDisplay, !karaoke.isKaraokeOn else { return }
        guard (lyrics?.syncedLyrics ?? []).indices.contains(index) else { return }
        if adjustTargetIndex == nil {
            adjustWasPlaying = isPlaying
            if isPlaying {
                onAdjustPause?()
            }
        }
        adjustTargetIndex = index
        adjustScope = scope
        adjustPreviewDelta = 0
    }

    /// 拖动中：只更新预览（不写 UserDefaults）。
    func handleAdjustDrag(translation: CGFloat) {
        let delta = LyricTimingAdjustment.dragDelta(translationHeight: translation)
        guard delta != adjustPreviewDelta else { return }
        adjustPreviewDelta = delta
    }

    /// 松手：一次性写 store。
    func commitAdjustDrag(translation: CGFloat) {
        guard let trackKey, let index = adjustTargetIndex else {
            adjustPreviewDelta = 0
            return
        }
        let delta = LyricTimingAdjustment.dragDelta(translationHeight: translation)
        switch adjustScope {
        case .line:
            let keys = lineOffsetStore.lineKeys(for: lyrics?.syncedLyrics ?? [])
            guard keys.indices.contains(index) else {
                adjustPreviewDelta = 0
                return
            }
            let base = lineOffsetStore.offset(trackKey: trackKey, line: keys[index])
            lineOffsetStore.setOffset(base + delta, trackKey: trackKey, line: keys[index])
        case .song:
            let value = LyricTimingAdjustment.committedSongOffset(
                base: songOffsetStore.offset(trackKey: trackKey),
                delta: delta,
                lineAdjustedLines: adjustLineAdjustedLines
            )
            songOffsetStore.setOffset(value, trackKey: trackKey)
        }
        adjustPreviewDelta = 0
    }

    /// ±0.1 / ±0.5：直接提交。
    func nudgeAdjust(by delta: TimeInterval) {
        guard let trackKey else { return }
        switch adjustScope {
        case .line:
            guard let index = adjustTargetIndex else { return }
            let keys = lineOffsetStore.lineKeys(for: lyrics?.syncedLyrics ?? [])
            guard keys.indices.contains(index) else { return }
            lineOffsetStore.nudge(delta, trackKey: trackKey, line: keys[index])
        case .song:
            let value = LyricTimingAdjustment.committedSongOffset(
                base: songOffsetStore.offset(trackKey: trackKey),
                delta: delta,
                lineAdjustedLines: adjustLineAdjustedLines
            )
            songOffsetStore.setOffset(value, trackKey: trackKey)
        }
        adjustPreviewDelta = 0
    }

    /// 归零：本行删该行记录；整首清该曲记录。
    func resetAdjust() {
        guard let trackKey else { return }
        switch adjustScope {
        case .line:
            guard let index = adjustTargetIndex else { return }
            let keys = lineOffsetStore.lineKeys(for: lyrics?.syncedLyrics ?? [])
            guard keys.indices.contains(index) else { return }
            lineOffsetStore.setOffset(0, trackKey: trackKey, line: keys[index])
        case .song:
            songOffsetStore.clear(trackKey: trackKey)
        }
        adjustPreviewDelta = 0
    }

    /// 完成：停止试听 → 清除调整态 → 原来在播就续播。
    func finishAdjust() {
        stopAudition()
        let wasPlaying = adjustWasPlaying
        adjustTargetIndex = nil
        adjustPreviewDelta = 0
        adjustWasPlaying = false
        if wasPlaying {
            onAdjustResume?()
        }
    }

    /// 切歌 / 面板销毁时兜底退出。
    func abortAdjustIfNeeded() {
        guard adjustTargetIndex != nil else { return }
        finishAdjust()
    }

    // MARK: 循环试听

    func toggleAudition() {
        guard adjustScope == .line else { return }
        if auditionRange != nil {
            stopAudition()
        } else {
            startAudition()
        }
    }

    func startAudition() {
        guard adjustScope == .line, let index = adjustTargetIndex else { return }
        guard let range = LyricTimingAdjustment.auditionRange(lines: adjustedSyncedLyrics, index: index) else {
            return
        }
        auditionRange = range
        onAdjustSeek?(range.start)
        onAdjustPlay?()
    }

    /// 停止循环并保持暂停（续播只在退出调整态时做）。
    func stopAudition() {
        guard auditionRange != nil else { return }
        auditionRange = nil
        onAdjustPausePlayback?()
    }

    func tickAudition(at time: TimeInterval) {
        guard let range = auditionRange else { return }
        guard LyricTimingAdjustment.shouldLoop(time: time, range: range) else { return }
        onAdjustSeek?(range.start)
    }

    // MARK: 右键菜单

    /// 右键菜单：进入调整条（本行 / 整首）+ 保留四档精确微调 + 归零。
    @ViewBuilder
    func timingAdjustMenu(for index: Int) -> some View {
        if let trackKey, !isStaticDisplay,
           let lines = lyrics?.syncedLyrics,
           lines.indices.contains(index) {
            let key = lineOffsetStore.lineKeys(for: lines)[index]
            let current = lineOffsetStore.offset(trackKey: trackKey, line: key)
            Text("lyrics_offset".localized + " " + LyricLineOffsetResolution.formatted(current))
            Divider()
            Button("lyrics_adjust_menu_line".localized) { beginAdjust(index: index, scope: .line) }
            Button("lyrics_adjust_menu_song".localized) { beginAdjust(index: index, scope: .song) }
            Divider()
            Button("−0.5s") { lineOffsetStore.nudge(-0.5, trackKey: trackKey, line: key) }
            Button("−0.1s") { lineOffsetStore.nudge(-0.1, trackKey: trackKey, line: key) }
            Button("+0.1s") { lineOffsetStore.nudge(0.1, trackKey: trackKey, line: key) }
            Button("+0.5s") { lineOffsetStore.nudge(0.5, trackKey: trackKey, line: key) }
            Button(Localized.lyricsOffsetReset) {
                lineOffsetStore.setOffset(0, trackKey: trackKey, line: key)
            }
        }
    }
}
