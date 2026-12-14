//
//  LyricAlignmentProgressSheet.swift
//  TingFi
//
//  歌词时间轴对齐的进度 / 结果 sheet（iOS 与 macOS 共用同一份实现）。
//  状态全部来自 `LyricAlignmentController`：这里不持有任务，只做展示与转发动作。
//

import SwiftUI

struct LyricAlignmentProgressSheet: View {
    let controller: LyricAlignmentController

    /// 恢复失败（写盘错误）时的行内提示：不弹 alert，避免和 sheet 抢焦点。
    @State private var revertFailureMessage: String?

    /// 整首偏移（按歌曲存；双端同一份，见 LyricSongOffsetStore）。
    /// 不再写设备延迟（iOS LyricOffsetStore / macOS DeleteSettings.lyricOffset）——
    /// 那是「按输出路由」的一层，调一首歌会连累所有歌（2026-12-14 修复）。
    @Environment(\.lyricSongOffsetStore) private var songOffsetStore
    /// 写后重算（sheet 是值类型视图，store 不是 @Observable）。
    @State private var songOffsetRevision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space16) {
            Text("lyrics.align.title".localized)
                .font(.headline)
            content
        }
        .padding(DesignTokens.space24)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
            .frame(minWidth: 360)
        #endif
    }

    // MARK: - 分状态内容

    @ViewBuilder
    private var content: some View {
        switch controller.state {
        case .idle:
            // sheet 由 state 驱动；idle 时理论上不会显示，这里只防关闭过程闪一帧。
            EmptyView()
        case let .running(progress, phase):
            runningContent(progress: progress, phase: phase)
        case let .finished(report):
            finishedContent(report)
        case let .failed(message):
            failedContent(message)
        }
    }

    private func runningContent(progress: Double, phase: LyricAlignmentController.Phase) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text(phaseText(phase))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ProgressView(value: progress)

            HStack {
                Spacer()
                Button("lyrics.align.cancel".localized) {
                    controller.cancel()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func finishedContent(_ report: LyricAlignmentReport) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            if !report.didWrite {
                // 质量门未通过：没有落库，提示原时间轴已保留（无「恢复」按钮）。
                // 口径与成功文案一致：覆盖率 / 命中行数 / 总行数 / 门槛，让用户看出差多少。
                Text(
                    "lyrics.align.result.keptOriginal".localized(
                        with: percent(for: report),
                        report.matchedCount,
                        report.lineCount,
                        Self.percent(forCoverage: LyricAlignmentService.minimumAlignmentCoverage)
                    )
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else if LyricAlignmentController.isLowMatch(report) {
                // 低质不自动回退（已写入）：给一行说明 + 一键恢复原时间轴。
                Text("lyrics.align.result.lowMatch".localized(with: percent(for: report)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(
                    "lyrics.align.result.success".localized(
                        with: percent(for: report),
                        report.matchedCount,
                        report.lineCount
                    )
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }

            if report.didWrite {
                offsetSection
            }

            if let revertFailureMessage {
                Text(revertFailureMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: DesignTokens.space12) {
                if report.didWrite, LyricAlignmentController.isLowMatch(report) {
                    Button("lyrics.align.result.revert".localized) {
                        revertAlignment()
                    }
                }
                Spacer()
                Button("lyrics.align.close".localized) {
                    controller.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failedContent(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space12) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("lyrics.align.close".localized) {
                    controller.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - 整首偏移（仅这首歌）

    /// 对齐结果预览 + 整首偏移：调整即写（sheet 关掉后歌词页仍生效）。
    /// 只在 `didWrite` 时显示；范围 ±5.0s / 0.1 步进（与逐行微调同一步进，跨端一致）。
    ///
    /// 写的是**本曲**的整首偏移（`LyricSongOffsetStore`），不是设备延迟：
    /// 设备延迟在设置页按输出路由校准，两者互不影响。
    @ViewBuilder
    private var offsetSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack {
                Text("lyrics_offset_song".localized)
                    .font(.subheadline)
                Spacer()
                Text(String(format: "%+.1f s", clampedOffset))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button(Localized.lyricsOffsetReset) {
                    resetOffset()
                }
                .buttonStyle(.borderless)
                .disabled(!offsetCanReset)
            }
            Slider(
                value: offsetBinding,
                in: -LyricSongOffsetResolution.maximumMagnitude ... LyricSongOffsetResolution.maximumMagnitude,
                step: LyricLineOffsetResolution.step
            )
            Text("lyrics.align.result.songOffsetHint".localized)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 当前曲目键（对齐任务的目标曲目）。
    private var offsetTrackKey: String? {
        controller.activeStableId
    }

    private var clampedOffset: Double {
        let magnitude = LyricSongOffsetResolution.maximumMagnitude
        return min(max(rawOffset, -magnitude), magnitude)
    }

    private var offsetBinding: Binding<Double> {
        Binding(
            get: { clampedOffset },
            set: { setOffset($0) }
        )
    }

    private var rawOffset: Double {
        _ = songOffsetRevision
        guard let key = offsetTrackKey else { return 0 }
        return songOffsetStore.offset(trackKey: key)
    }

    private var offsetCanReset: Bool {
        rawOffset != 0
    }

    private func setOffset(_ value: Double) {
        guard let key = offsetTrackKey else { return }
        songOffsetStore.setOffset(value, trackKey: key)
        songOffsetRevision += 1
    }

    private func resetOffset() {
        guard let key = offsetTrackKey else { return }
        songOffsetStore.clear(trackKey: key)
        songOffsetRevision += 1
    }

    // MARK: - 动作

    private func revertAlignment() {
        guard let stableId = controller.activeStableId else { return }
        do {
            try controller.revert(stableId: stableId)
        } catch {
            AppLog.error(.ui, "Lyrics alignment revert failed: \(error)")
            revertFailureMessage = "lyrics.align.error.revert".localized
        }
    }

    // MARK: - 文案

    private func phaseText(_ phase: LyricAlignmentController.Phase) -> String {
        switch phase {
        case .installingAssets:
            return "lyrics.align.phase.installing".localized
        case .transcribing:
            return "lyrics.align.phase.transcribing".localized
        case .aligning:
            return "lyrics.align.phase.aligning".localized
        }
    }

    private func percent(for report: LyricAlignmentReport) -> Int {
        Self.percent(forCoverage: report.coverage)
    }

    /// 覆盖率（0…1）→ 整数百分比（四舍五入）。报告覆盖率与质量门门槛共用同一换算口径。
    private static func percent(forCoverage coverage: Double) -> Int {
        Int((coverage * 100).rounded())
    }
}

// MARK: - 宿主挂载

private struct LyricAlignmentSheetModifier: ViewModifier {
    let controller: LyricAlignmentController

    func body(content: Content) -> some View {
        // 在 body 里读 state：@Observable 的依赖追踪只覆盖 body 内的读取。
        let presented = controller.presentsSheet
        content.sheet(
            isPresented: Binding(
                get: { presented },
                set: { newValue in
                    if !newValue { controller.dismiss() }
                }
            )
        ) {
            #if os(iOS)
                LyricAlignmentProgressSheet(controller: controller)
                    .presentationDetents([.height(250)])
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled(controller.isRunning)
                    // 弹窗玻璃：与播放页其它玻璃面同一套 .ultraThinMaterial
                    // （系统 sheet 默认底是纯白卡片，与整页玻璃风格不一致）。
                    .presentationBackground(.ultraThinMaterial)
            #else
                // 弹窗玻璃：sheet 在 macOS 上是独立窗口，整窗玻璃下不来，走唯一入口
                // macSheetGlass()（封面模糊 + 雾面 + 窗口透明；开关关闭时自动回落系统底）。
                LyricAlignmentProgressSheet(controller: controller)
                    .interactiveDismissDisabled(controller.isRunning)
                    .macSheetGlass()
            #endif
        }
    }
}

extension View {
    /// 挂一次即可：对齐状态机有内容时弹进度 sheet（运行中禁止下滑关闭，取消走按钮）。
    /// controller 由宿主传入（视图层不写 `.shared`，见 ViewSharedSingletonContractTests）。
    func lyricAlignmentSheet(controller: LyricAlignmentController) -> some View {
        modifier(LyricAlignmentSheetModifier(controller: controller))
    }
}
