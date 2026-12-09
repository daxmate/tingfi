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

    #if os(iOS)
        /// 歌词延迟补偿（组合根注入；按输出路由存）。nil = 预览未装配，滑杆只读。
        @Environment(LyricOffsetStore.self) private var lyricOffsetStore: LyricOffsetStore?
    #else
        /// macOS 沿用设置页的全局 lyricOffset（DeleteSettings.lyricOffset）。
        @State private var macSettings = DeleteSettings.load()
    #endif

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

    // MARK: - 整体偏移微调

    /// 对齐结果预览 + 整体偏移：调整即写（sheet 关掉后歌词页仍生效）。
    /// 只在 `didWrite` 时显示；范围 ±1.0s / 0.05 步进（对齐后通常只剩几十~几百毫秒的偏差）。
    @ViewBuilder
    private var offsetSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack {
                Text(Localized.lyricsOffset)
                    .font(.subheadline)
                Spacer()
                Text(String(format: "%+.2f s", clampedOffset))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button(Localized.lyricsOffsetReset) {
                    resetOffset()
                }
                .buttonStyle(.borderless)
                .disabled(!offsetCanReset)
            }
            Slider(value: offsetBinding, in: -1.0 ... 1.0, step: 0.05)
            Text("lyrics.align.result.offsetHint".localized)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var clampedOffset: Double {
        min(max(rawOffset, -1.0), 1.0)
    }

    private var offsetBinding: Binding<Double> {
        Binding(
            get: { clampedOffset },
            set: { setOffset($0) }
        )
    }

    private var rawOffset: Double {
        #if os(iOS)
            lyricOffsetStore?.manualOffset ?? lyricOffsetStore?.effectiveOffset ?? 0
        #else
            macSettings.lyricOffset
        #endif
    }

    private var offsetCanReset: Bool {
        #if os(iOS)
            lyricOffsetStore?.manualOffset != nil
        #else
            macSettings.lyricOffset != 0
        #endif
    }

    private func setOffset(_ value: Double) {
        #if os(iOS)
            lyricOffsetStore?.setManualOffset(value)
        #else
            macSettings.lyricOffset = value
            macSettings.save()
        #endif
    }

    private func resetOffset() {
        #if os(iOS)
            lyricOffsetStore?.clearManualOffset()
        #else
            macSettings.lyricOffset = 0
            macSettings.save()
        #endif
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
