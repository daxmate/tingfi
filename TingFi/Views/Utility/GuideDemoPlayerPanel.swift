//
//  GuideDemoPlayerPanel.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 演示的「更多控制」面板；Mac 设置页不含帮助目录）
//
//  1:1 复刻真实 CollapsiblePlayerControls 的展开工具行：一排 4 个**透明图标**
//  （播放顺序 / 队列 / 隔空播放 / 删除），没有底板、圆角、描边、分页圆点、文字标签，
//  也不压暗其它内容。行高 s(72)、图标 s(20)（顺序）/ s(28)（其余）、左右 s(8)，
//  由父级播放页的底部 VStack 自然上推（位置在三键行下方，间距 s(18)）。
//  点按不在这里用 Button：外壳的 DragGesture 会吃掉事件，命中由 GuideDemoState 按坐标判定。
//

import SwiftUI

/// 展开面板的四键行（顺序 / 队列 / 隔空播放 / 删除）
struct DemoPlayerToolRow: View {
    let width: CGFloat
    let orderMode: PlaybackOrderMode
    /// 正在做按下反馈的键（0 顺序 / 1 队列 / 2 隔空播放 / 3 删除）
    let pressed: Int?
    /// 顺序键的点按环（自动分镜用）
    let orderTap: Double
    let accentColor: Color

    var body: some View {
        HStack(spacing: DesignTokens.space0) {
            item(0, icon: orderMode.systemImageName, size: DemoPhoneMetrics.s(20), tint: orderTint)
            Spacer(minLength: DesignTokens.space0)
            item(1, icon: "list.bullet", size: DemoPhoneMetrics.s(28), tint: .white)
            Spacer(minLength: DesignTokens.space0)
            item(2, icon: "airplayaudio", size: DemoPhoneMetrics.s(28), tint: .white)
            Spacer(minLength: DesignTokens.space0)
            item(3, icon: "trash", size: DemoPhoneMetrics.s(28), tint: .white)
        }
        .padding(.horizontal, DemoPhoneMetrics.s(8))
        .frame(width: width, height: DemoPhoneMetrics.s(72))
    }

    /// 顺序态用主色，其余三态用主题色（镜像 PlayerControlCopy.playOrder 的 isActive 判定）
    private var orderTint: Color {
        orderMode == .sequential ? .white : accentColor
    }

    private func item(_ index: Int, icon: String, size: CGFloat, tint: Color) -> some View {
        Image(systemName: icon)
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(tint.opacity(pressed == index ? 0.5 : 0.88))
            .frame(width: DemoPhoneMetrics.s(56), height: DemoPhoneMetrics.s(72))
            .overlay {
                if index == 0, orderTap > 0 {
                    Circle()
                        .strokeBorder(accentColor.opacity(0.85 * orderTap), lineWidth: 1.2)
                        .frame(width: size * 2.1, height: size * 2.1)
                }
            }
    }
}
