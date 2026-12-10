//
//  GuideDemoChrome.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「设置类」演示的共用外壳与视觉常量；Mac 不含帮助目录）
//
//  第二类屏幕族（设置 / 媒体库 / 歌单 / 同步）共用的尺寸口径、明暗两套系统色、
//  手机外壳、导航条、分类行、首页分区行、开关与底部 toast。
//  几何只有这一份：页面的命中区（各 *Metrics）与这里的排版读同一组常量。
//

import SwiftUI

// MARK: - 通用视觉常量

/// 第二类演示的尺寸口径（200×434；真实 393×852 ×0.51 后再按可读性微调）
enum GuideDemoUI {
    // 字号
    static let navTitle: CGFloat = 9
    static let largeTitle: CGFloat = 13
    static let rowTitle: CGFloat = 8.5
    static let rowSubtitle: CGFloat = 6.5
    static let sectionHeader: CGFloat = 6.5
    static let cardTitle: CGFloat = 7.5
    static let cardCount: CGFloat = 6.5
    static let chipLabel: CGFloat = 8
    static let hint: CGFloat = 7
    static let tiny: CGFloat = 6
    static let deviceID: CGFloat = 5.5
    static let number: CGFloat = 8
    static let successIcon: CGFloat = 26
    static let confirmIcon: CGFloat = 13
    static let chevron: CGFloat = 6
    static let backIcon: CGFloat = 10
    static let iconSmall: CGFloat = 9
    static let iconRow: CGFloat = 12
    static let iconCard: CGFloat = 16
    static let iconHome: CGFloat = 24

    // 几何
    static let navHeight: CGFloat = 34
    static let pagePad: CGFloat = 8
    static let contentWidth: CGFloat = 184
    static let cardPad: CGFloat = 8
    static let rowHeight: CGFloat = 22
    static let iconBox: CGFloat = 14
    static let homeIconBox: CGFloat = 30
    static let homeRowHeight: CGFloat = 44
    static let homeRowGap: CGFloat = 4
    static let radiusCard: CGFloat = 6
    static let radiusIcon: CGFloat = 4
    static let radiusChip: CGFloat = 4
    static let toggleW: CGFloat = 26
    static let toggleH: CGFloat = 16
    static let toggleKnob: CGFloat = 14
    static let chipHeight: CGFloat = 17
    static let sectionGap: CGFloat = 10
    static let quoteCorner: CGFloat = 3
    static let toastHeight: CGFloat = 22
    /// 卡片底部的 accent 淡光晕（设置类页面背景，不用纯白卡片堆叠）
    static let glowHeight: CGFloat = 180
}

// MARK: - 明暗两套系统色

struct GuideDemoPalette {
    let background: Color
    let card: Color
    let primary: Color
    let secondary: Color
    let separator: Color
    let field: Color

    static let light = GuideDemoPalette(
        background: Color(hex: "F2F2F7"),
        card: .white,
        primary: Color(hex: "1C1C1E"),
        secondary: Color(hex: "8E8E93"),
        separator: Color(hex: "D1D1D6"),
        field: Color(hex: "EFEFF4")
    )

    static let dark = GuideDemoPalette(
        background: .black,
        card: Color(hex: "1C1C1E"),
        primary: .white,
        secondary: Color(hex: "8E8E93"),
        separator: Color(hex: "38383A"),
        field: Color(hex: "2C2C2E")
    )
}

// MARK: - 手机外壳与提示（第一批的播放页与本批共用）

struct DemoPhoneShell<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
            .background(Color(hex: "08080C"))
            .clipShape(RoundedRectangle(cornerRadius: DemoPhoneMetrics.corner))
            .overlay {
                RoundedRectangle(cornerRadius: DemoPhoneMetrics.corner)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
    }
}

struct DemoHintPill: View {
    var body: some View {
        Text(Localized.guideDemoTryIt)
            .font(.system(size: DemoPhoneMetrics.hintFont, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, DesignTokens.space10)
            .padding(.vertical, DesignTokens.space2)
            .background(.white.opacity(0.14), in: Capsule())
            .padding(.bottom, DesignTokens.space2)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

// MARK: - 导航条 / 卡片背景 / 通用行

enum GuideDemoChrome {
    /// 左上返回箭头命中区（全部页面共用）
    static let backRect = CGRect(x: 2, y: 12, width: 24, height: 24)
}

struct GuideDemoNavBar: View {
    let title: String
    let accentColor: Color
    let palette: GuideDemoPalette
    var showsBack = false
    var trailing: String?

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: GuideDemoUI.navTitle, weight: .semibold))
                .foregroundStyle(palette.primary)
                .lineLimit(1)

            HStack(spacing: DesignTokens.space0) {
                if showsBack {
                    Image(systemName: "chevron.left")
                        .font(.system(size: GuideDemoUI.backIcon, weight: .semibold))
                        .foregroundStyle(palette.primary)
                        .frame(width: 22, alignment: .leading)
                }
                Spacer(minLength: DesignTokens.space0)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: GuideDemoUI.hint))
                        .foregroundStyle(accentColor)
                }
            }
            .padding(.horizontal, GuideDemoUI.pagePad)
        }
        .frame(width: DemoPhoneMetrics.width, height: GuideDemoUI.navHeight)
    }
}

struct GuideDemoCardBackground: View {
    let palette: GuideDemoPalette
    let y: CGFloat
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
            .fill(palette.card)
            .demoPlace(
                x: GuideDemoUI.pagePad,
                y: y,
                width: GuideDemoUI.contentWidth,
                height: height
            )
    }
}

struct GuideDemoSectionHeader: View {
    let text: String
    let palette: GuideDemoPalette
    let y: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: GuideDemoUI.sectionHeader))
            .foregroundStyle(palette.secondary)
            .demoPlace(
                x: GuideDemoUI.pagePad + 2,
                y: y,
                width: GuideDemoUI.contentWidth,
                height: 9
            )
    }
}

/// 设置分类行（图标格 14 + 标题 + chevron）
struct GuideDemoCategoryRow: View {
    let icon: String
    let title: String
    let tint: Color
    let palette: GuideDemoPalette
    var showsChevron = true

    var body: some View {
        HStack(spacing: DesignTokens.space6) {
            Image(systemName: icon)
                .font(.system(size: GuideDemoUI.iconSmall, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: GuideDemoUI.iconBox, height: GuideDemoUI.iconBox)
                .background(
                    RoundedRectangle(cornerRadius: GuideDemoUI.radiusIcon, style: .continuous)
                        .fill(tint.opacity(0.16))
                )

            Text(title)
                .font(.system(size: GuideDemoUI.rowTitle))
                .foregroundStyle(palette.primary)
                .lineLimit(1)

            Spacer(minLength: DesignTokens.space0)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: GuideDemoUI.chevron, weight: .semibold))
                    .foregroundStyle(palette.secondary)
            }
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(height: GuideDemoUI.rowHeight)
    }
}

/// 首页分区行（30×30 图标格 + 标题 + 副标题 + chevron）
struct GuideDemoHomeRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let tint: Color
    let accentColor: Color

    var body: some View {
        HStack(spacing: DesignTokens.space8) {
            ZStack {
                RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                    .fill(tint.opacity(0.2))
                Image(systemName: icon)
                    .font(.system(size: GuideDemoUI.iconRow, weight: .medium))
                    .foregroundStyle(tint)
            }
            .frame(width: GuideDemoUI.homeIconBox, height: GuideDemoUI.homeIconBox)

            VStack(alignment: .leading, spacing: DesignTokens.space0) {
                Text(title)
                    .font(.system(size: GuideDemoUI.rowTitle))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: GuideDemoUI.rowSubtitle))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: DesignTokens.space0)

            Image(systemName: "chevron.right")
                .font(.system(size: GuideDemoUI.chevron, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(width: GuideDemoUI.contentWidth, height: GuideDemoUI.homeRowHeight)
        .background(
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(.ultraThinMaterial)
                .opacity(0.8)
        )
        .cornerRadius(GuideDemoUI.radiusCard)
        .shadow(color: accentColor.opacity(0.15), radius: 4, x: 0, y: 2)
    }
}

/// 系统风格开关（26×16）
struct GuideDemoToggle: View {
    let on: Bool
    let accentColor: Color

    var body: some View {
        Capsule()
            .fill(on ? accentColor : Color(hex: "E9E9EB"))
            .frame(width: GuideDemoUI.toggleW, height: GuideDemoUI.toggleH)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: GuideDemoUI.toggleKnob, height: GuideDemoUI.toggleKnob)
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                    .padding(.horizontal, DesignTokens.space2 - 1)
            }
            .animation(.easeInOut(duration: 0.18), value: on)
    }
}

/// 底部 toast（导入结果）
struct GuideDemoToastView: View {
    let toast: DemoToast

    var body: some View {
        HStack(spacing: DesignTokens.space4) {
            Image(systemName: toast.icon)
                .font(.system(size: GuideDemoUI.hint, weight: .medium))
                .foregroundStyle(toast.isSuccess ? Color.green : Color.blue)
            Text(toast.text)
                .font(.system(size: GuideDemoUI.hint, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, GuideDemoUI.cardPad)
        .frame(height: GuideDemoUI.toastHeight)
        .background(
            RoundedRectangle(cornerRadius: GuideDemoUI.radiusCard, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
        )
        .demoPlace(
            x: GuideDemoUI.pagePad,
            y: DemoPhoneMetrics.height - 30,
            width: GuideDemoUI.contentWidth,
            height: GuideDemoUI.toastHeight,
            alignment: .center
        )
    }
}

// MARK: - 布局助手（ZStack(.topLeading) 内的绝对定位）

extension View {
    /// 以页面左上角为原点的绝对定位（宽高即命中几何）
    func demoPlace(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        alignment: Alignment = .leading
    ) -> some View {
        frame(width: width, height: height, alignment: alignment)
            .offset(x: x, y: y)
    }
}

/// 设置类页面的整页底色：系统分组灰底 + 底部一条 accent 淡光晕
struct GuideDemoPageBackground: View {
    let palette: GuideDemoPalette
    let accentColor: Color

    var body: some View {
        ZStack(alignment: .bottom) {
            palette.background
            Ellipse()
                .fill(accentColor.opacity(0.10))
                .frame(width: DemoPhoneMetrics.width * 1.4, height: GuideDemoUI.glowHeight)
                .blur(radius: 40)
                .offset(y: GuideDemoUI.glowHeight * 0.35)
        }
    }
}
