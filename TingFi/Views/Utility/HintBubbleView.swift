//
//  HintBubbleView.swift
//  TingFi
//
// target: ios-only
//
//  锚定式首次提示气泡（与 HintCardView 同族，复用 HintSystem 的一次性判定）：
//  - arrowEdge 决定箭头朝向：.top = 箭头朝上（气泡挂在锚点下方）／.bottom = 箭头朝下
//  - 毛玻璃卡片 + 同材质三角箭头 + 细描边 + 轻阴影；最大宽度 360
//  - 自动消失 8 秒（Task 计时，onDisappear 取消）；点卡片任意处或 X / 「知道了」也关闭
//  - 命中区域只覆盖卡片本身：箭头与卡片外区域不拦截页面手势
//  - 不自持全局状态、不新建单例；强调色由调用方传入
//

import SwiftUI

struct HintBubbleView: View {
    let title: String
    let detail: String?
    let accentColor: Color
    /// .top = 箭头朝上（气泡在锚点下方）；.bottom = 箭头朝下（气泡在锚点上方）
    let arrowEdge: VerticalEdge
    let onDismiss: () -> Void

    /// 自动消失计时（8 秒）；显示期间不重复触发
    private static let autoDismissNanoseconds: UInt64 = 8_000_000_000
    @State private var autoDismissTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            if arrowEdge == .top {
                BubbleArrow(pointsUp: true)
                    .fill(.ultraThinMaterial)
                    .frame(width: DesignTokens.space20, height: DesignTokens.space10)
                    .accessibilityHidden(true)
            }

            card

            if arrowEdge == .bottom {
                BubbleArrow(pointsUp: false)
                    .fill(.ultraThinMaterial)
                    .frame(width: DesignTokens.space20, height: DesignTokens.space10)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: 360)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            HStack(alignment: .top, spacing: DesignTokens.space8) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: DesignTokens.space12)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: DesignTokens.font12, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: DesignTokens.space24, height: DesignTokens.space24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel(Localized.hintDismiss)
            }

            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer(minLength: DesignTokens.space0)
                Button(action: onDismiss) {
                    Text(Localized.hintGotIt)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(accentColor)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(DesignTokens.space12)
        // 卡片最大宽度封顶：布局内插入时卡片外区域自然不拦截手势
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.15), radius: 10, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radius16)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.radius16))
        .onTapGesture(perform: onDismiss)
        .onAppear {
            autoDismissTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.autoDismissNanoseconds)
                guard !Task.isCancelled else { return }
                onDismiss()
            }
        }
        .onDisappear {
            autoDismissTask?.cancel()
            autoDismissTask = nil
        }
        .transition(.opacity.combined(with: .scale(scale: 0.92)))
    }
}

/// 气泡箭头：等腰三角（不回退到图片资源），填充同款毛玻璃材质。
private struct BubbleArrow: Shape {
    let pointsUp: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if pointsUp {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}

#Preview {
    VStack(spacing: DesignTokens.space40) {
        HintBubbleView(
            title: "左右滑封面切歌",
            detail: "向左滑下一首，向右滑上一首；点小歌词窗看歌词",
            accentColor: .blue,
            arrowEdge: .top,
            onDismiss: {}
        )
        HintBubbleView(
            title: "上滑展开更多控制",
            detail: "音量、均衡器、播放模式都在里面；下滑收起",
            accentColor: .blue,
            arrowEdge: .bottom,
            onDismiss: {}
        )
    }
    .padding()
}
