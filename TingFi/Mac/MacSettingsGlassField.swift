//
//  MacSettingsGlassField.swift
//  TingFi
//  TingFiMac target only.
//
//  毛玻璃输入框统一外观（唯一实现）：单行 TextField / SecureField（MacSettingsGlassField）与
//  多行 TextEditor（MacSettingsGlassTextEditor）共用同一份内表面配方 MacGlassFieldSurface。
//  生效判据唯一实现 MacGlassFieldActivation：设置窗作用域或主窗作用域任一为真；
//  不生效时单行回落原生 .roundedBorder，多行不加任何修饰（平台原样）。
//  跨端调用入口在 Views/Shared/MacGlassPresentation.swift（iOS 原样透传）。
//

import SwiftUI

/// 毛玻璃输入框内表面的唯一视觉配方（单行 / 多行共用；色彩 / 圆角 / padding 只写这一份）。
private struct MacGlassFieldSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.radius6, style: .continuous)
        content
            .padding(.horizontal, DesignTokens.space8)
            .padding(.vertical, DesignTokens.space4)
            .background(shape.fill(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.38)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

/// 毛玻璃输入外观的生效判据唯一实现：设置窗作用域或主窗作用域任一为真。
/// 两个输入修饰器（单行 / 多行）都从这里取，不另写条件。
enum MacGlassFieldActivation {
    static func isActive(settingsActive: Bool, windowActive: Bool) -> Bool {
        settingsActive || windowActive
    }
}

/// 设置窗内的输入框（TextField / SecureField）外观。
///
/// 玻璃生效：.plain + 低透明度纯色底 + 细描边，与整窗玻璃同调。
/// 刻意不叠 material——输入框面积小，再引一层模糊采样会「雾上加雾」（v1 教训）；
/// 浅色档 0.38、深色档 0.12，深色下不能出现白块。
/// 不生效：维持原生 .roundedBorder，其余一切不加（与改造前逐像素一致）。
///
/// 判据（2026-11-24）：macSettingsGlassActive || macWindowGlassActive ——
/// 设置窗内前者为真（外观零变化），主窗内容页（如「为你推荐」输入框）读后者；
/// 两种场景互斥，不允许再写第二份输入框样式。
/// 跨端入口 .macSettingsGlassField() 在 MacGlassPresentation.swift（iOS 原样透传）。
struct MacSettingsGlassField: ViewModifier {
    @Environment(\.macSettingsGlassActive) private var settingsActive
    @Environment(\.macWindowGlassActive) private var windowActive

    private var isActive: Bool {
        MacGlassFieldActivation.isActive(settingsActive: settingsActive, windowActive: windowActive)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive {
            content
                .textFieldStyle(.plain)
                .modifier(MacGlassFieldSurface())
        } else {
            content.textFieldStyle(.roundedBorder)
        }
    }
}

/// 多行输入（TextEditor）的同一入口体系外观：玻璃生效时同圆角 / 描边 / 底色 / padding；
/// 不生效时不加任何修饰（保持平台原样）。
struct MacSettingsGlassTextEditor: ViewModifier {
    @Environment(\.macSettingsGlassActive) private var settingsActive
    @Environment(\.macWindowGlassActive) private var windowActive

    private var isActive: Bool {
        MacGlassFieldActivation.isActive(settingsActive: settingsActive, windowActive: windowActive)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive {
            content
                .scrollContentBackground(.hidden)
                .modifier(MacGlassFieldSurface())
        } else {
            content
        }
    }
}
