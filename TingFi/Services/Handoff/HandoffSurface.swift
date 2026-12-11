//
//  HandoffSurface.swift
//  TingFi
//
//  iPhone ↔ Mac 接力播放（T12）· 界面可见性登记 + 接收失败轻提示。
//
//  为什么用令牌集合而不是布尔：iOS 迷你播放条与全屏播放页可能同时存在
//  （fullScreenCover 覆盖时底层仍在视图树里），Mac 播放页与迷你窗是两个窗口；
//  任一界面可见即应发布。onDisappear 只移除自己的令牌，不会误杀另一端。
//
//  视图经环境注入拿 HandoffCoordinator（组合根装配），不直连 .shared。
//

import SwiftUI

struct HandoffSurfaceModifier: ViewModifier {
    @Environment(HandoffCoordinator.self) private var handoff
    let surface: HandoffSurface
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { handoff.setSurface(surface, visible: isActive) }
            .onDisappear { handoff.setSurface(surface, visible: false) }
            .onChange(of: isActive) { _, newValue in
                handoff.setSurface(surface, visible: newValue)
            }
    }
}

extension View {
    /// 登记「本视图正在展示播放态」。isActive = false 时视为不可见。
    func handoffSurface(_ surface: HandoffSurface, isActive: Bool = true) -> some View {
        modifier(HandoffSurfaceModifier(surface: surface, isActive: isActive))
    }

    /// 接收失败的轻提示（顶部条；4s 自动消失，由 coordinator 计时）。
    func handoffNoticeOverlay() -> some View {
        overlay(alignment: .top) { HandoffNoticeOverlay() }
    }
}

struct HandoffNoticeOverlay: View {
    @Environment(HandoffCoordinator.self) private var handoff

    var body: some View {
        if let notice = handoff.notice {
            Text(notice.message)
                .font(.system(size: DesignTokens.font14, weight: .medium))
                .padding(.horizontal, DesignTokens.space16)
                .padding(.vertical, DesignTokens.space12)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.radius12)
                        .fill(.regularMaterial)
                )
                .padding(.top, DesignTokens.space8)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .allowsHitTesting(false)
        }
    }
}
