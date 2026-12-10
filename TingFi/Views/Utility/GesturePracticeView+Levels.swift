//
//  GesturePracticeView+Levels.swift
//  TingFi
//
// target: ios-only（手势练习场三关视图；仅 iOS 使用）
//
//  三关判定全部复用生产逻辑：
//  - 第 1 关：ArtworkSwipeDecision（阈值 / 方向）
//  - 第 2 关：PlayerPageGesture.shouldExpandMoreControls / shouldCollapseMoreControls
//  - 第 3 关：纯视觉（不驱动 KaraokeController）
//

import SwiftUI

// MARK: - 第 1 关：左右滑切歌

struct GesturePracticeSwipeLevelView: View {
    @Environment(\.appAccentColor) private var accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isPassed: Bool
    let onPassed: () -> Void
    let onNext: () -> Void

    /// 与需求一致的练习卡尺寸（判定宽度 = 卡片宽度）
    private let cardSize: CGFloat = 300
    private let cardLimitRatio: CGFloat = 0.6

    @State private var offset: CGFloat = 0
    @State private var sampleIndex = 0
    @State private var didPass = false
    @State private var isLeaving = false
    @State private var feedback: String?

    var body: some View {
        VStack(spacing: DesignTokens.space24) {
            PracticeLevelHeader(
                title: Localized.practiceSwipeTitle,
                hint: Localized.practiceSwipeHint
            )

            artworkCard

            Text(Localized.practiceSample(sampleIndex + 1))
                .font(.subheadline.weight(.medium))
                .foregroundColor(.primary)

            Text(feedback ?? Localized.practiceSwipeHint)
                .font(.footnote)
                .foregroundColor(feedback == nil ? .secondary : accentColor)
                .multilineTextAlignment(.center)
                .animation(.easeOut(duration: 0.2), value: feedback)
                .frame(minHeight: DesignTokens.space20)

            Spacer(minLength: DesignTokens.space8)

            if isPassed || didPass {
                PracticeNextButton(accentColor: accentColor, action: onNext)
            }
        }
        .padding(.horizontal, DesignTokens.space24)
        .padding(.vertical, DesignTokens.space16)
    }

    private var artworkCard: some View {
        RoundedRectangle(cornerRadius: DesignTokens.radius24)
            .fill(artworkGradient)
            .frame(width: cardSize, height: cardSize)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: DesignTokens.font70, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
            .offset(x: offset)
            .gesture(swipeGesture)
            .accessibilityElement()
            .accessibilityLabel(Localized.practiceSwipeHint)
            .accessibilityAddTraits(.allowsDirectInteraction)
    }

    private var artworkGradient: LinearGradient {
        let directions: [(UnitPoint, UnitPoint)] = [
            (.topLeading, .bottomTrailing),
            (.bottomLeading, .topTrailing),
            (.leading, .trailing),
        ]
        let points = directions[sampleIndex % directions.count]
        return LinearGradient(
            colors: [accentColor, accentColor.opacity(0.5)],
            startPoint: points.0,
            endPoint: points.1
        )
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: ArtworkSwipeDecision.minimumDistance)
            .onChanged { value in
                guard !isLeaving else { return }
                let limit = cardSize * cardLimitRatio
                offset = max(-limit, min(limit, value.translation.width))
            }
            .onEnded { value in
                guard !isLeaving else { return }
                let translation = value.translation.width
                let projected = value.predictedEndTranslation.width

                guard ArtworkSwipeDecision.shouldCommit(
                    translation: translation,
                    projected: projected,
                    width: cardSize
                ), let direction = ArtworkSwipeDecision.direction(
                    translation: translation,
                    projected: projected
                ) else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        offset = 0
                    }
                    return
                }

                completeSwipe(direction)
            }
    }

    private func completeSwipe(_ direction: ArtworkSwipeDirection) {
        if !didPass {
            didPass = true
            onPassed()
        }
        feedback = Localized.practiceSwipeSuccess
        ActionFeedbackHaptics.lightImpact()

        guard !reduceMotion else {
            advanceSample()
            return
        }

        isLeaving = true
        let exitOffset = direction == .previous ? cardSize * 1.2 : -cardSize * 1.2
        withAnimation(.easeOut(duration: 0.22)) {
            offset = exitOffset
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            advanceSample()
        }
    }

    private func advanceSample() {
        isLeaving = false
        offset = 0
        sampleIndex = (sampleIndex + 1) % 3
    }
}

// MARK: - 第 2 关：上滑展开控制

struct GesturePracticeExpandLevelView: View {
    @Environment(\.appAccentColor) private var accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isPassed: Bool
    let onPassed: () -> Void
    let onNext: () -> Void

    @State private var isExpanded = false
    @State private var dragOffset: CGFloat = 0
    @State private var didPass = false
    @State private var feedback: String?

    var body: some View {
        VStack(spacing: DesignTokens.space24) {
            PracticeLevelHeader(
                title: Localized.practiceExpandTitle,
                hint: Localized.practiceExpandHint
            )

            miniPlayer

            Text(feedback ?? Localized.practiceExpandHint)
                .font(.footnote)
                .foregroundColor(feedback == nil ? .secondary : accentColor)
                .multilineTextAlignment(.center)
                .frame(minHeight: DesignTokens.space20)

            Spacer(minLength: DesignTokens.space8)

            if isPassed || didPass {
                PracticeNextButton(accentColor: accentColor, action: onNext)
            }
        }
        .padding(.horizontal, DesignTokens.space24)
        .padding(.vertical, DesignTokens.space16)
    }

    private var miniPlayer: some View {
        VStack(spacing: DesignTokens.space0) {
            HStack(spacing: DesignTokens.space12) {
                RoundedRectangle(cornerRadius: DesignTokens.radius8)
                    .fill(LinearGradient(
                        colors: [accentColor, accentColor.opacity(0.5)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: "music.note")
                            .foregroundColor(.white.opacity(0.9))
                    }

                Text(Localized.practiceSample(1))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)

                Spacer(minLength: DesignTokens.space8)

                Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                    .font(.system(size: DesignTokens.font12, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(DesignTokens.space16)

            if isExpanded {
                expandedPanel
                    .padding(.horizontal, DesignTokens.space16)
                    .padding(.bottom, DesignTokens.space16)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)

            HStack(spacing: DesignTokens.space24) {
                Image(systemName: "backward.fill")
                Image(systemName: "play.fill")
                    .font(.system(size: DesignTokens.font20))
                    .foregroundColor(.primary)
                Image(systemName: "forward.fill")
            }
            .font(.system(size: DesignTokens.font16))
            .foregroundColor(.secondary)
            .padding(.vertical, DesignTokens.space12)
        }
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: DesignTokens.radius16))
        .offset(y: dragOffset)
        .gesture(expandGesture)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Localized.practiceExpandHint)
    }

    private var expandedPanel: some View {
        VStack(spacing: DesignTokens.space12) {
            HStack(spacing: DesignTokens.space12) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: DesignTokens.font12))
                    .foregroundColor(.secondary)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.15))
                        .frame(height: 4)
                    Capsule()
                        .fill(accentColor)
                        .frame(width: 90, height: 4)
                    Circle()
                        .fill(.white)
                        .frame(width: 12, height: 12)
                        .offset(x: 84)
                }
                .frame(maxWidth: .infinity)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Localized.practiceExpandVolume)

            HStack(alignment: .bottom, spacing: DesignTokens.space4) {
                ForEach(Array(Self.eqBars.enumerated()), id: \.offset) { bar in
                    Capsule()
                        .fill(accentColor.opacity(0.8))
                        .frame(width: 6, height: bar.element)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Localized.practiceExpandEQ)

            HStack(spacing: DesignTokens.space8) {
                Image(systemName: "repeat")
                    .font(.system(size: DesignTokens.font12, weight: .semibold))
                    .foregroundColor(accentColor)

                ForEach(0 ..< 3, id: \.self) { index in
                    Circle()
                        .fill(index == 0 ? accentColor : Color.white.opacity(0.25))
                        .frame(width: 5, height: 5)
                }

                Spacer(minLength: DesignTokens.space8)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Localized.practiceExpandRepeat)
        }
    }

    private static let eqBars: [CGFloat] = [10, 22, 14, 28, 18, 24, 12]

    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: ArtworkSwipeDecision.minimumDistance)
            .onChanged { value in
                let height = value.translation.height

                if !isExpanded, PlayerPageGesture.shouldExpandMoreControls(translationHeight: height) {
                    expand()
                } else if isExpanded, PlayerPageGesture.shouldCollapseMoreControls(translationHeight: height) {
                    collapse()
                }

                // 跟手限幅：展开方向最多 -30pt，收起方向最多 +20pt
                dragOffset = isExpanded
                    ? max(0, min(20, height))
                    : min(0, max(-30, height))
            }
            .onEnded { _ in
                withAnimation(motionAnimation) {
                    dragOffset = 0
                }
            }
    }

    private var motionAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.8)
    }

    private func expand() {
        if !didPass {
            didPass = true
            onPassed()
        }
        feedback = Localized.practiceExpandSuccess
        ActionFeedbackHaptics.lightImpact()

        if reduceMotion {
            isExpanded = true
        } else {
            withAnimation(motionAnimation) {
                isExpanded = true
            }
        }
    }

    private func collapse() {
        if reduceMotion {
            isExpanded = false
        } else {
            withAnimation(motionAnimation) {
                isExpanded = false
            }
        }
    }
}

// MARK: - 第 3 关：点歌词进跟唱

struct GesturePracticeKaraokeLevelView: View {
    @Environment(\.appAccentColor) private var accentColor

    let isPassed: Bool
    let onPassed: () -> Void
    let onNext: () -> Void

    @State private var activeLine: Int?
    @State private var didPass = false

    private let lineCount = 5

    var body: some View {
        VStack(spacing: DesignTokens.space24) {
            PracticeLevelHeader(
                title: Localized.practiceKaraokeTitle,
                hint: Localized.practiceKaraokeHint
            )

            lyricsCard

            if activeLine != nil {
                karaokeBanner
            }

            Spacer(minLength: DesignTokens.space8)

            if isPassed || didPass {
                PracticeNextButton(accentColor: accentColor, action: onNext)
            }
        }
        .padding(.horizontal, DesignTokens.space24)
        .padding(.vertical, DesignTokens.space16)
    }

    private var lyricsCard: some View {
        VStack(spacing: DesignTokens.space4) {
            ForEach(0 ..< lineCount, id: \.self) { index in
                Button {
                    selectLine(index)
                } label: {
                    Text(Localized.practiceKaraokeLine(index + 1))
                        .font(activeLine == index ? .body.weight(.semibold) : .body)
                        .foregroundColor(activeLine == index ? accentColor : .primary.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DesignTokens.space12)
                        .padding(.vertical, DesignTokens.space10)
                        .background(
                            RoundedRectangle(cornerRadius: DesignTokens.radius8)
                                .fill(activeLine == index ? accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(DesignTokens.space12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: DesignTokens.radius16))
    }

    private var karaokeBanner: some View {
        HStack(spacing: DesignTokens.space8) {
            Image(systemName: "waveform")
                .foregroundColor(accentColor)
            Text(Localized.practiceKaraokeSuccess)
                .font(.footnote.weight(.medium))
                .foregroundColor(.primary)
            Spacer(minLength: DesignTokens.space8)
        }
        .padding(DesignTokens.space12)
        .background(accentColor.opacity(0.14), in: Capsule())
        .transition(.opacity)
    }

    private func selectLine(_ index: Int) {
        withAnimation(.easeOut(duration: 0.18)) {
            activeLine = index
        }
        if !didPass {
            didPass = true
            onPassed()
            ActionFeedbackHaptics.lightImpact()
        }
    }
}

// MARK: - 共用小组件

/// 关卡标题 + 一句提示
private struct PracticeLevelHeader: View {
    let title: String
    let hint: String

    var body: some View {
        VStack(spacing: DesignTokens.space8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundColor(.primary)
            Text(hint)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 「下一关」主按钮（通过后出现）
private struct PracticeNextButton: View {
    let accentColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(Localized.practiceNext)
                .font(.headline)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DesignTokens.space12)
                .background(accentColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DesignTokens.space24)
    }
}
