//
//  MacOpenFileCoordinator.swift
//  TingFi
//
//  macOS 文件关联（T7）的生产装配：把 AppKit 打开事件接到
//  `MacOpenFileSession`（决策/去重逻辑见 MacOpenFilePlanner.swift）。
//
//  入口（两条，去重由 session 负责）：
//    1. MacAppDelegate.application(_:open:) —— 双击文件 / 右键「打开方式」/ 拖到 Dock 图标
//    2. TingFiMacApp 主窗 .onOpenURL —— SwiftUI 侧兜底（系统把 file URL 投到场景时）
//
//  `tingfi://` scheme 不受影响：这里只收 `isFileURL`，其它 URL 原样忽略。
//

import AppKit
import Foundation

@MainActor
enum MacOpenFileCoordinator {
    private static let session = MacOpenFileSession(dependencies: .live)

    /// 处理一批打开事件（非文件 URL 直接忽略，不改变 scheme 行为）。
    static func open(urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        Task { @MainActor in
            let outcomes = await session.open(files)
            for (url, outcome) in zip(files, outcomes) {
                MacScanLogger.log("open-file: \(url.lastPathComponent) -> \(outcome.logLabel)")
            }
            if outcomes.contains(where: { $0 == .importedButNotIndexed }) {
                MacScanLogger.log("open-file: imported but not indexed yet (queued for scan)")
            }
        }
    }
}

private extension MacOpenFileOutcome {
    var logLabel: String {
        switch self {
        case .playedInLibrary: return "played (already in library)"
        case .importedAndPlayed: return "imported + played"
        case .importedButNotIndexed: return "imported (not indexed yet)"
        case .duplicate: return "duplicate (ignored)"
        case let .rejected(reason): return "rejected: \(reason.rawValue)"
        }
    }
}

// MARK: - 生产依赖

extension MacOpenFileSession.Dependencies {
    @MainActor
    static var live: Self {
        Self(
            isSupported: { MacImportNaming.isImportable(url: $0) },
            lookupStableId: { path in
                // 路径归一化/多形态兜底全在 getTrack(byPath:)，这里不复制第二套判据。
                (try? DatabaseManager.shared.getTrack(byPath: path))?.stableId
            },
            importFiles: { urls in
                await MacImportService.importFiles(urls)
                // 冷启动场景：主窗视图可能还没挂上，收不到 .libraryFolderContentChanged，
                // 这里显式走索引器唯一入口补一次（扫描中会自动排队）。
                LibraryIndexer.shared.requestScan()
            },
            play: { stableId in
                guard let track = try? DatabaseManager.shared.getTrack(byStableId: stableId) else {
                    MacScanLogger.log("open-file: play skipped, track missing stableId=\(stableId)")
                    return
                }
                DesktopWindowsManager.shared.showMainWindow()
                await AppCoordinator.shared.playTrack(track, queue: [track])
            },
            willImport: { url in
                NotificationCenter.default.post(
                    name: .libraryImportStarted,
                    object: nil,
                    userInfo: ["count": 1, "file": url.lastPathComponent]
                )
            },
            prepare: {
                // 冷启动双击文件：打开事件可能早于 AppCoordinator.initialize() 完成。
                // 有界等待（30s），超时则继续（查库会自然判空 → 走导入）。
                let deadline = Date().addingTimeInterval(30)
                while !AppCoordinator.shared.isInitialized, Date() < deadline {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        )
    }
}
