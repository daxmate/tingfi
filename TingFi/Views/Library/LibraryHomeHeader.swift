//
//  LibraryHomeHeader.swift
//  TingFi
//
// target: ios-only（媒体库首页标题行：iOS 真机 LibraryView 与帮助页演示共用）
//
//  2026-12-10 从 LibraryView.swift 的 body 里原样拆出（视觉与交互不变）。
//  拆出来的动机：帮助页「收起播放页后露出的媒体库首页」改成正组件复刻，
//  标题行必须与真机同一份实现，不能再手绘一遍图标/字号/状态点。
//
//  同族文件：Views/Library/LibraryView.swift（视图壳）、LibraryView+SectionRow.swift（分区行）。
//

import SwiftUI

/// 媒体库首页的布局常量（真机与演示画布共用一份，改间距两边一起变）
enum LibraryHomeLayout {
    /// 首页分区之间的间距（真机 16）
    static let rowSpacing = DesignTokens.space16
    /// 首页内容四周内边距（真机 16）
    static let contentPadding = DesignTokens.space16
    /// 底部留白：给悬浮迷你播放条让位（真机 100）
    static let bottomPadding = DesignTokens.space100
    /// AppLogo 边长（真机 32）
    static let logoSide: CGFloat = 32
    /// 连接状态圆点直径（真机 10）
    static let statusDot: CGFloat = 10
}

/// 媒体库首页标题行：AppLogo + 「音乐库」+ 连接状态点 + 搜索 / 统计 / 设置三键。
/// 只渲染；状态与动作由宿主给（真机读 passiveSync，演示直接给常量）。
struct LibraryHomeHeaderView: View {
    /// 桌面端连接状态：连接中转圈
    let isConnecting: Bool
    /// 桌面端连接状态：已连接亮绿，否则灰
    let isConnected: Bool
    let onSearch: () -> Void
    let onStats: () -> Void
    let onSettings: () -> Void

    /// App 强调色（读环境值；根注入见 ContentView / TingFiMacApp）
    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        HStack(alignment: .center) {
            HStack(spacing: DesignTokens.space10) {
                Image("AppLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: LibraryHomeLayout.logoSide, height: LibraryHomeLayout.logoSide)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radius8))

                Text(Localized.library)
                    .responsiveLibraryTitleFont()
                    .foregroundColor(.primary)
            }

            Spacer()

            HStack(spacing: DesignTokens.space20) {
                // 桌面端连接状态指示（常驻；无点击交互）
                // 亮绿 = 已连接；转圈 = 连接中；灰 = 未连接。
                // 取色口径与 SyncSettingsView 一致（isConnected ? .green : .secondary）；
                // 状态→文案映射的唯一实现是 IOSPassiveSyncPresenter（此处不落文案）。
                Group {
                    if isConnecting {
                        ProgressView()
                            .scaleEffect(0.7)
                            .progressViewStyle(CircularProgressViewStyle(tint: accentColor))
                    } else {
                        Circle()
                            .fill(isConnected ? Color.green : Color.secondary)
                            .frame(width: LibraryHomeLayout.statusDot, height: LibraryHomeLayout.statusDot)
                    }
                }
                .frame(width: DesignTokens.font26, height: DesignTokens.font26)
                .padding(.bottom, DesignTokens.space4)

                // 搜索（中间）
                Button(action: onSearch) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: DesignTokens.font26, weight: .medium))
                        .foregroundColor(accentColor)
                }

                // 统计
                Button(action: onStats) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: DesignTokens.font26, weight: .medium))
                        .foregroundColor(accentColor)
                }

                // 设置
                Button(action: onSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: DesignTokens.font26, weight: .medium))
                        .foregroundColor(accentColor)
                }
            }
        }
        // 两边各留 4，真机与演示共用：真机外层 16 + 4 = 20，演示画布同为 16 + 4，
        // 留白收在组件内部才是单一来源（宿主不要再补标题行左右 padding）。
        .padding(.leading, DesignTokens.space4)
        .padding(.trailing, DesignTokens.space4)
    }
}
