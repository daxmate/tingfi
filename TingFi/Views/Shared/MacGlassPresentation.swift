//
//  MacGlassPresentation.swift
//  TingFi
//
//  毛玻璃呈现层统一入口（macOS 自动挂玻璃，iOS 等价原 .sheet / .popover）。
//
//  为什么必须有统一入口：sheet / popover / 独立窗口在 macOS 上都是**独立 NSWindow**，
//  主窗与设置窗那层封面模糊底下不来。此前每个页面各自在内容根手写 `.macSheetGlass()`，
//  新页面必漏（2.9.0 后 5 处漏玻璃即此因）。改为只在**呈现点**调用本文件入口：
//    - `.macGlassSheet(isPresented: / item:)` → 自动包装 `.macSheetGlass()`（或设置窗谱系 `.macSettingsGlassScene()`）；
//    - `.macGlassPopover(isPresented:)` → 同上；
//    - 独立窗口场景见 `macGlassWindowScene()`（TingFi/Mac/MacSheetGlass.swift，复用同一套配方）。
//
//  配方 / 判据不在这里重写：只委托既有唯一实现
//  `PlayerGlassBackground.isActive` / `MacSheetGlass` / `MacSettingsGlassScene` / `MacWindowGlass`。
//  幂等 / 自去重：
//    - 设置窗谱系（`macSettingsGlassActive` 为真）→ 走 `MacSettingsGlassScene`（与既有设置窗 sheet 行为一致）；
//    - 其余 → 走 `MacSheetGlass(isPresentationRoot: true)`：作为呈现根强制生效（嵌套 sheet 是独立窗口，
//      不能被上层 sheet 注入的 `macSheetGlassActive` 静默压掉），并在窗内注入 `macSheetGlassActive`
//      让内容根残留的手写 `.macSheetGlass()` 自动让位 ⇒ 同一窗口只铺一层；
//    - 与 `macSettingsGlassScene()` 不叠层（设置谱系只走 scene）。
//  开关关 / 系统降低透明度 → MacSheetGlass / MacSettingsGlassScene 自身不生效、不动窗口属性，逐项还原现状。
//
//  iOS 分支：原样 .sheet / .popover，行为零变化（共享文件 iOS 端不引入任何玻璃修饰器）。
//

import SwiftUI

/// 呈现内容走哪种玻璃谱系：默认自动（继承设置窗作用域则为设置窗场景，其余为 sheet 玻璃）。
/// 仅用于呈现点位于场景环境修饰器之外的设置窗根（MacSettingsView 的 EQ sheet），其余一律自动。
enum MacGlassPresentationScope {
    case automatic
    case standard
    case settingsScene
}

extension View {
    /// 统一 sheet 呈现（isPresented 版）：macOS 自动挂毛玻璃，iOS 等价 `.sheet`。
    func macGlassSheet<Content: View>(
        isPresented: Binding<Bool>,
        onDismiss: (() -> Void)? = nil,
        scope: MacGlassPresentationScope = .automatic,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            MacGlassPresentedContent(scope: scope) { content() }
        }
    }

    /// 统一 sheet 呈现（item 版）：macOS 自动挂毛玻璃，iOS 等价 `.sheet(item:)`。
    func macGlassSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        onDismiss: (() -> Void)? = nil,
        scope: MacGlassPresentationScope = .automatic,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item, onDismiss: onDismiss) { item in
            MacGlassPresentedContent(scope: scope) { content(item) }
        }
    }

    /// 统一 popover 呈现：macOS 自动挂毛玻璃，iOS 等价 `.popover`。
    func macGlassPopover<Content: View>(
        isPresented: Binding<Bool>,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        arrowEdge: Edge = .top,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) {
            MacGlassPresentedContent(scope: .automatic) { content() }
        }
    }
}

/// 呈现内容根：按所在谱系选择唯一玻璃入口（仅 macOS 编译；iOS 原样透传）。
private struct MacGlassPresentedContent<Content: View>: View {
    let scope: MacGlassPresentationScope
    let content: () -> Content

    var body: some View {
        #if os(macOS)
            MacGlassPresentedContentBody(scope: scope, content: content)
        #else
            content()
        #endif
    }
}

#if os(macOS)
    /// macOS 呈现内容根：设置窗谱系走 `macSettingsGlassScene()`（同设置窗 sheet 既有行为），
    /// 其余走 `MacSheetGlass(isPresentationRoot: true)`（呈现根强制生效 + 窗内自去重）。
    private struct MacGlassPresentedContentBody<Content: View>: View {
        @Environment(\.macSettingsGlassActive) private var settingsSceneActive
        let scope: MacGlassPresentationScope
        let content: () -> Content

        private var usesSettingsScene: Bool {
            switch scope {
            case .settingsScene: return true
            case .standard: return false
            case .automatic: return settingsSceneActive
            }
        }

        var body: some View {
            if usesSettingsScene {
                content().macSettingsGlassScene()
            } else {
                content().modifier(MacSheetGlass(isPresentationRoot: true))
            }
        }
    }
#endif
