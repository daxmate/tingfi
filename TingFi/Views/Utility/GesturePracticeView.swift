//
//  GesturePracticeView.swift
//  TingFi
//
// target: ios-only（帮助中心「手势练习场」：3 关引导 + 完成页；仅 iOS 使用）
//
//  设计约束：
//  - 完全离线：不驱动 PlayerEngine / KaraokeController 的任何写操作，只做视觉练习。
//  - 关卡判定复用生产逻辑（ArtworkSwipeDecision / PlayerPageGesture），不写第二份阈值。
//  - 通关标记只落本机（GesturePracticeStore），换设备不通用。
//

import SwiftUI

struct GesturePracticeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var accentColor

    /// 本机通关标记（练习场是独立 sheet，不需要 App 级状态）
    @State private var store = GesturePracticeStore()
    @State private var levelIndex = 0
    /// 本次会话已通过的关卡（即时反馈 + 进度点；持久化在 store）
    @State private var passedLevels: Set<PracticeLevel> = []
    @State private var isShowingCompletion = false

    private let levels = PracticeLevel.allCases

    private var currentLevel: PracticeLevel {
        levels[min(levelIndex, levels.count - 1)]
    }

    var body: some View {
        ZStack {
            ScreenSpecificBackgroundView(screen: .player)
                .ignoresSafeArea()

            VStack(spacing: DesignTokens.space0) {
                if isShowingCompletion {
                    GesturePracticeCompletionView(
                        passedLevels: passedLevels,
                        accentColor: accentColor,
                        onGoPlayer: { dismiss() },
                        onRestart: restart
                    )
                } else {
                    header
                    levelContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: loadPassedLevels)
    }

    // MARK: - 头部（关闭 / 关卡序号 / 进度点 / 跳过）

    private var header: some View {
        VStack(spacing: DesignTokens.space12) {
            HStack(spacing: DesignTokens.space12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: DesignTokens.font14, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Localized.practiceClose)

                Spacer(minLength: DesignTokens.space8)

                Text(Localized.practiceLevel(levelIndex + 1, levels.count))
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)

                Spacer(minLength: DesignTokens.space8)

                Button(Localized.practiceSkip, action: advance)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(accentColor)
                    .buttonStyle(.plain)
            }

            HStack(spacing: DesignTokens.space8) {
                ForEach(levels) { level in
                    Capsule()
                        .fill(dotColor(for: level))
                        .frame(width: level == currentLevel ? 18 : 8, height: 8)
                }
            }
            .animation(.easeOut(duration: 0.2), value: levelIndex)
        }
        .padding(.horizontal, DesignTokens.space20)
        .padding(.top, DesignTokens.space8)
    }

    private func dotColor(for level: PracticeLevel) -> Color {
        if level == currentLevel { return accentColor }
        // 非当前关：已通过 → 半亮；未通过 → 暗
        return passedLevels.contains(level) ? Color.white.opacity(0.75) : Color.white.opacity(0.22)
    }

    // MARK: - 当前关卡

    @ViewBuilder
    private var levelContent: some View {
        switch currentLevel {
        case .swipeTrack:
            GesturePracticeSwipeLevelView(
                isPassed: passedLevels.contains(.swipeTrack),
                onPassed: { markPassed(.swipeTrack) },
                onNext: advance
            )
        case .expandControls:
            GesturePracticeExpandLevelView(
                isPassed: passedLevels.contains(.expandControls),
                onPassed: { markPassed(.expandControls) },
                onNext: advance
            )
        case .karaoke:
            GesturePracticeKaraokeLevelView(
                isPassed: passedLevels.contains(.karaoke),
                onPassed: { markPassed(.karaoke) },
                onNext: advance
            )
        }
    }

    // MARK: - 状态流转

    private func loadPassedLevels() {
        passedLevels = Set(levels.filter { store.hasPassed($0) })
    }

    private func markPassed(_ level: PracticeLevel) {
        store.markPassed(level)
        passedLevels.insert(level)
    }

    /// 下一关；已是最后一关则进完成页
    private func advance() {
        if levelIndex + 1 < levels.count {
            levelIndex += 1
        } else {
            isShowingCompletion = true
        }
    }

    private func restart() {
        store.reset()
        passedLevels = []
        levelIndex = 0
        isShowingCompletion = false
    }
}

// MARK: - 完成页

private struct GesturePracticeCompletionView: View {
    let passedLevels: Set<PracticeLevel>
    let accentColor: Color
    let onGoPlayer: () -> Void
    let onRestart: () -> Void

    private var isCompleted: Bool {
        passedLevels.count == PracticeLevel.allCases.count
    }

    var body: some View {
        ScrollView {
            VStack(spacing: DesignTokens.space24) {
                Spacer(minLength: DesignTokens.space24)

                Image(systemName: isCompleted ? "rosette" : "hand.tap")
                    .font(.system(size: DesignTokens.font60, weight: .medium))
                    .foregroundColor(accentColor)

                VStack(spacing: DesignTokens.space8) {
                    Text(Localized.practiceCompleteTitle)
                        .font(.title2.weight(.semibold))
                    Text(Localized.practiceCompleteSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }

                if isCompleted {
                    badge
                }

                VStack(spacing: DesignTokens.space12) {
                    ForEach(PracticeLevel.allCases) { level in
                        levelRow(level)
                    }
                }
                .padding(DesignTokens.space16)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: DesignTokens.radius16))

                VStack(spacing: DesignTokens.space12) {
                    Button(action: onGoPlayer) {
                        Text(Localized.practiceGoPlayer)
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, DesignTokens.space12)
                            .background(accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onRestart) {
                        Text(Localized.practiceAgain)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, DesignTokens.space12)
                            .background(
                                Capsule().stroke(accentColor.opacity(0.5), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Text(Localized.practiceFooter)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, DesignTokens.space24)
            }
            .padding(.horizontal, DesignTokens.space24)
        }
    }

    private var badge: some View {
        VStack(spacing: DesignTokens.space4) {
            Text(Localized.practiceBadge)
                .font(.footnote.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, DesignTokens.space16)
                .padding(.vertical, DesignTokens.space6)
                .background(accentColor, in: Capsule())

            Text(Localized.practiceBadgeNote)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func levelRow(_ level: PracticeLevel) -> some View {
        let passed = passedLevels.contains(level)
        return HStack(spacing: DesignTokens.space12) {
            Image(systemName: passed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: DesignTokens.font18, weight: .medium))
                .foregroundColor(passed ? accentColor : .secondary)

            Text(levelTitle(level))
                .font(.subheadline)
                .foregroundColor(passed ? .primary : .secondary)

            Spacer(minLength: DesignTokens.space8)
        }
    }

    private func levelTitle(_ level: PracticeLevel) -> String {
        switch level {
        case .swipeTrack: return Localized.practiceSwipeTitle
        case .expandControls: return Localized.practiceExpandTitle
        case .karaoke: return Localized.practiceKaraokeTitle
        }
    }
}
