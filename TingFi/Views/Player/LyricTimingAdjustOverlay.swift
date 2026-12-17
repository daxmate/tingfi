//
//  LyricTimingAdjustOverlay.swift
//  TingFi
//
//  全屏歌词页的「调整态」：长按拾起一行 → 底部面板（本行 / 整首 + 数值 + ± 微调 + 试听 + 完成）。
//
//  分工：
//   · 本文件 = 手势 modifier + 面板视图 + `LyricsView` 的调整态逻辑（纯 UI，不连 PlayerEngine）
//   · 播放控制全部走 `LyricsView` 的可选闭包（由 LiveLyricsSheet 注入：暂停 / 续播 / seek / 播放）
//   · 偏移的量化 / 夹紧 / 预览解算全在 `LyricTimingAdjustment`（纯逻辑），这里不手写
//
//  轴换算：闭包参数一律是**歌词轴**时间；`+deviceOffset` 的换算在 LiveLyricsSheet 里做，
//  面板与 LyricsView 都不知道设备偏移。
//
// target: ios-only
//

import SwiftUI
import UIKit

// MARK: - 行手势

/// 调整态进入手势的时间常数（唯一事实源，测试与注释同源引用）。
enum LyricTimingAdjustGesture {
    /// 长按进入调整态的阈值（秒）。
    ///
    /// 必须明显大于页面级双击等待窗口：真机 2026-12-17 反馈，0.35s 时阈值与双击等待
    /// 窗口（约 0.3s）过于接近，单击歌词行会被误判为长按而进入调整态。
    static let enterHoldDuration: TimeInterval = 0.5
    /// 页面级双击跟唱（`TapGesture(count: 2)`）的等待窗口（秒）。
    ///
    /// SwiftUI 使用系统判定窗口（约 0.3s，不可直接配置），这里显式记下作为
    /// `enterHoldDuration` 的下限依据（测试断言严格大于该值）。
    static let pageDoubleTapWindow: TimeInterval = 0.3
}

/// 长按 0.5s 拾起 + 竖向拖动（上拖提前 / 下拖延后）。
///
/// 用 `LongPressGesture.sequenced(before: DragGesture)`：先长按进入调整态，再连续拖动，
/// 与行内的单击（跳播）和页面级双击（跟唱）互不抢占；阈值取自
/// `LyricTimingAdjustGesture.enterHoldDuration`。
struct LyricTimingDragGestureModifier: ViewModifier {
    let index: Int
    let isEnabled: Bool
    let onBegin: (Int) -> Void
    let onDrag: (Int, CGFloat) -> Void
    let onEnd: (Int, CGFloat) -> Void
    @State private var began = false

    func body(content: Content) -> some View {
        if isEnabled {
            content.gesture(
                LongPressGesture(minimumDuration: LyricTimingAdjustGesture.enterHoldDuration)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { value in
                        switch value {
                        case .first(true):
                            guard !began else { return }
                            began = true
                            onBegin(index)
                        case let .second(true, drag?):
                            guard began else { return }
                            onDrag(index, drag.translation.height)
                        default:
                            break
                        }
                    }
                    .onEnded { value in
                        began = false
                        if case let .second(true, drag?) = value {
                            onEnd(index, drag.translation.height)
                        } else {
                            onEnd(index, 0)
                        }
                    }
            )
        } else {
            content
        }
    }
}

// MARK: - 条件右键 / 长按菜单

/// 只在 `isEnabled` 时挂菜单（跟唱模式保留旧的四档兜底；普通模式改走长按 + 拖动）。
struct ConditionalContextMenuModifier<MenuContent: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let menu: () -> MenuContent

    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu(menuItems: menu)
        } else {
            content
        }
    }
}

// MARK: - 调整面板

/// 底部调整面板：分段范围 + 当前值 + ± 微调 + 试听 + 完成。
struct LyricTimingAdjustPanel: View {
    @Environment(\.appAccentColor) private var accentColor

    let scope: LyricAdjustScope
    let valueText: String
    let showsAudition: Bool
    let isAuditioning: Bool
    let isAdjustable: Bool
    let onScopeChange: (LyricAdjustScope) -> Void
    let onNudge: (TimeInterval) -> Void
    let onReset: () -> Void
    let onToggleAudition: () -> Void
    let onDone: () -> Void

    private var scopeBinding: Binding<LyricAdjustScope> {
        Binding(get: { scope }, set: { onScopeChange($0) })
    }

    var body: some View {
        VStack(spacing: DesignTokens.space8) {
            HStack(spacing: DesignTokens.space12) {
                Picker("lyrics_offset_song", selection: scopeBinding) {
                    ForEach(LyricAdjustScope.allCases, id: \.rawValue) { item in
                        Text(item.titleKey.localized).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(valueText)
                    .font(.system(size: DesignTokens.font15, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .monospacedDigit()
                    .frame(minWidth: 62, alignment: .trailing)
            }

            HStack(spacing: DesignTokens.space8) {
                nudgeButton("-0.5", delta: -0.5)
                nudgeButton("-0.1", delta: -0.1)
                Button(action: onReset) {
                    Text("lyrics_offset_reset".localized)
                        .font(.system(size: DesignTokens.font13, weight: .medium))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, DesignTokens.space8)
                .padding(.vertical, DesignTokens.space6)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(.secondary.opacity(0.3), lineWidth: 1))

                nudgeButton("+0.1", delta: 0.1)
                nudgeButton("+0.5", delta: 0.5)

                Spacer(minLength: DesignTokens.space8)

                if showsAudition {
                    Button(action: onToggleAudition) {
                        Image(systemName: isAuditioning ? "stop.fill" : "play.fill")
                            .font(.system(size: DesignTokens.font13, weight: .semibold))
                            .foregroundStyle(isAuditioning ? accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(DesignTokens.space8)
                    .background(Circle().fill(.ultraThinMaterial))
                    .overlay(Circle().stroke(accentColor.opacity(isAuditioning ? 0.6 : 0.25), lineWidth: 1))
                    .help("lyrics_adjust_audition".localized)
                }

                Button(action: onDone) {
                    Text("lyrics_adjust_done".localized)
                        .font(.system(size: DesignTokens.font14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, DesignTokens.space16)
                        .padding(.vertical, DesignTokens.space8)
                        .background(Capsule().fill(accentColor))
                }
                .buttonStyle(.plain)
            }

            Text("lyrics_adjust_hint".localized)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DesignTokens.space12)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius16, style: .continuous)
                .stroke(accentColor.opacity(0.25), lineWidth: 1)
        )
        .padding(.horizontal, DesignTokens.space16)
        .opacity(isAdjustable ? 1 : 0.6)
    }

    private func nudgeButton(_ title: String, delta: TimeInterval) -> some View {
        Button {
            onNudge(delta)
        } label: {
            Text(title)
                .font(.system(size: DesignTokens.font13, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 40)
                .padding(.vertical, DesignTokens.space6)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(accentColor.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 调整态逻辑

extension LyricsView {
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

    /// 面板数值 = 已提交值 + 拖动预览值（整首范围按「只套逐行偏移」的基线夹紧）。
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

    /// 渲染用行数组：套上已提交的两层偏移 + 本次拖动预览（不只动目标行/整首）。
    func adjustDisplayLines(_ base: [LyricsLine]) -> [LyricsLine] {
        guard adjustTargetIndex != nil else { return base }
        guard let trackKey else { return base }
        return LyricTimingAdjustment.previewLines(
            lines: lyrics?.syncedLyrics ?? [],
            lineOffsets: lineOffsetStore.offsets(trackKey: trackKey),
            songOffset: songOffsetStore.offset(trackKey: trackKey),
            scope: adjustScope,
            targetIndex: adjustTargetIndex ?? 0,
            previewDelta: adjustPreviewDelta
        )
    }

    /// 底部面板（仅调整态显示）。
    @ViewBuilder
    var adjustPanelOverlay: some View {
        if adjustTargetIndex != nil {
            VStack(spacing: DesignTokens.space0) {
                Spacer(minLength: DesignTokens.space0)
                LyricTimingAdjustPanel(
                    scope: adjustScope,
                    valueText: adjustValueText,
                    showsAudition: adjustScope == .line,
                    isAuditioning: auditionRange != nil,
                    isAdjustable: trackKey != nil,
                    onScopeChange: { scope in
                        stopAudition()
                        adjustScope = scope
                        adjustPreviewDelta = 0
                    },
                    onNudge: { delta in
                        nudgeAdjust(by: delta)
                    },
                    onReset: {
                        resetAdjust()
                    },
                    onToggleAudition: {
                        toggleAudition()
                    },
                    onDone: {
                        finishAdjust()
                    }
                )
                .padding(.bottom, DesignTokens.space16)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: 进入 / 退出

    /// 长按拾起：暂停播放、记住是否在播、切到「本行」。
    func enterAdjustMode(at index: Int) {
        guard trackKey != nil, !karaoke.isKaraokeOn else { return }
        guard (lyrics?.syncedLyrics ?? []).indices.contains(index) else { return }
        if adjustTargetIndex == nil {
            adjustWasPlaying = isPlaying
            if isPlaying {
                onAdjustPause?()
            }
            adjustScope = .line
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        adjustTargetIndex = index
        adjustPreviewDelta = 0
    }

    /// 拖动中：只更新预览（禁止 60Hz 写 UserDefaults）。
    func handleAdjustDrag(index: Int, translation: CGFloat) {
        guard adjustTargetIndex == index else {
            enterAdjustMode(at: index)
            return
        }
        let delta = LyricTimingAdjustment.dragDelta(translationHeight: translation)
        guard delta != adjustPreviewDelta else { return }
        adjustPreviewDelta = delta
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// 松手：一次性写 store。
    func commitAdjustDrag(index: Int, translation: CGFloat) {
        guard let trackKey, adjustTargetIndex == index else {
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

    /// ±0.1 / ±0.5：直接提交（不经过预览）。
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
        UISelectionFeedbackGenerator().selectionChanged()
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

    /// 页面关闭 / 切歌时兜底退出（与「完成」同口径）。
    func abortAdjustIfNeeded() {
        guard adjustTargetIndex != nil else { return }
        finishAdjust()
    }

    // MARK: 循环试听

    /// 开关试听（只在本行范围可用）。
    func toggleAudition() {
        guard adjustScope == .line else { return }
        if auditionRange != nil {
            stopAudition()
        } else {
            startAudition()
        }
    }

    /// 开启：算区间 → seek 到起点 → 播放。
    func startAudition() {
        guard adjustScope == .line, let index = adjustTargetIndex else { return }
        guard let range = LyricTimingAdjustment.auditionRange(lines: adjustedSyncedLyrics, index: index) else {
            return
        }
        auditionRange = range
        onAdjustSeek?(range.start)
        onAdjustPlay?()
    }

    /// 关闭：停止循环并保持暂停（不自动续播 —— 续播只在退出调整态时做）。
    func stopAudition() {
        guard auditionRange != nil else { return }
        auditionRange = nil
        onAdjustPausePlayback?()
    }

    /// 每个播放 tick 检查：到达区间末端 → seek 回起点（复用现有 currentTime，不新增定时器）。
    func tickAudition(at time: TimeInterval) {
        guard let range = auditionRange else { return }
        guard LyricTimingAdjustment.shouldLoop(time: time, range: range) else { return }
        onAdjustSeek?(range.start)
    }
}
