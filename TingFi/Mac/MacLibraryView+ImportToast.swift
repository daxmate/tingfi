//
//  MacLibraryView+ImportToast.swift
//  TingFi
//
//  曲库导入的瞬时提示（T7 从 MacLibraryView.swift 原样搬出：主片已到 600 行结构预算）。
//  状态仍在主片（importToast / importToastTask），这里只负责呈现与计时。
//

import SwiftUI

extension MacLibraryView {
    func importToastLabel(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .padding(.horizontal, DesignTokens.space12)
            .padding(.vertical, DesignTokens.space8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.gray.opacity(0.3), lineWidth: 1))
            .padding(.bottom, DesignTokens.space40)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    /// 打开文件（T7）导入开始 → 常驻提示，等完成通知替换。
    /// 不自动消失：慢导入时否则会出现「无提示空窗」。
    func handleLibraryImportStarted() {
        importToastTask?.cancel()
        withAnimation { importToast = Localized.openFileImporting }
    }

    /// 曲库导入完成通知 → toast（原 body 内联实现，行为逐行不变）
    func handleLibraryImportFinished(_ note: Notification) {
        let count: Int = (note.userInfo?["count"] as? Int) ?? 0
        let skipped: Int = (note.userInfo?["skipped"] as? Int) ?? 0
        // 审计 D2：跳过数以前写而不读（用户只看到「已导入 0 首」）→ 上屏
        if count > 0, skipped > 0 {
            showImportToast(Localized.dragImportPartial(imported: count, skipped: skipped))
        } else {
            showImportToast(Localized.dragImportSuccess(count: count))
        }
    }

    /// 分片：跨文件可见（原 private）
    func showImportToast(_ message: String) {
        importToastTask?.cancel()
        withAnimation { importToast = message }
        importToastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { importToast = nil }
        }
    }
}
