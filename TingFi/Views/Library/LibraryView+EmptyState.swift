//
//  LibraryView+EmptyState.swift
//  TingFi
//
// target: ios-only
//
//  曲库空状态（首次安装 / 曲库被清空时占位）：
//  - 强调色淡圆 + music.note 图标 + 标题 / 副标题
//  - 两步导入说明（编号圆 1、2）
//  - 主按钮「打开「文件」App 导入」走 onImport（复用 LibraryView 现有 showMusicPicker，
//    不新建导入入口）；次按钮「查看功能与手势」走 onOpenGuide
//

import SwiftUI

struct LibraryEmptyStateView: View {
    let onImport: () -> Void
    let onOpenGuide: () -> Void

    @Environment(\.appAccentColor) private var accentColor

    var body: some View {
        VStack(spacing: DesignTokens.space24) {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.12))
                    .frame(width: 96, height: 96)

                Image(systemName: "music.note")
                    .font(.system(size: DesignTokens.font36, weight: .medium))
                    .foregroundColor(accentColor)
            }
            .accessibilityHidden(true)

            VStack(spacing: DesignTokens.space8) {
                Text(Localized.libraryEmptyTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.center)

                Text(Localized.libraryEmptySubtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: DesignTokens.space16) {
                stepRow(
                    number: 1,
                    title: Localized.libraryEmptyStep1Title,
                    detail: Localized.libraryEmptyStep1Detail
                )
                stepRow(
                    number: 2,
                    title: Localized.libraryEmptyStep2Title,
                    detail: Localized.libraryEmptyStep2Detail
                )
            }

            VStack(spacing: DesignTokens.space12) {
                Button(action: onImport) {
                    Text(Localized.libraryEmptyImportButton)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DesignTokens.space12)
                        .background(accentColor, in: RoundedRectangle(cornerRadius: DesignTokens.radius12))
                }
                .buttonStyle(.plain)

                Button(action: onOpenGuide) {
                    Text(Localized.libraryEmptyGuideButton)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(accentColor)
                        .padding(.vertical, DesignTokens.space4)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 360)
    }

    private func stepRow(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.space12) {
            Text("\(number)")
                .font(.footnote.weight(.semibold))
                .foregroundColor(accentColor)
                .frame(width: DesignTokens.space24, height: DesignTokens.space24)
                .background(Circle().fill(accentColor.opacity(0.12)))

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: DesignTokens.space0)
        }
    }
}

#Preview {
    LibraryEmptyStateView(onImport: {}, onOpenGuide: {})
        .padding()
}
