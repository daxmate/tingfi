//
//  MacOpenFilePlanner.swift
//  TingFi
//
//  macOS 文件关联（T7）的纯决策 + 执行状态机。
//
//  拍板口径（2026-12-10）：双击音频文件 / 右键「打开方式 TingFi」/ 拖到 Dock 图标
//  → **已在库直接播；不在库先导入再播**，导入期有可见提示，且不重复导入/复制。
//
//  本文件刻意不引用 DatabaseManager / AppCoordinator / SwiftUI：所有外部能力经
//  `MacOpenFileSession.Dependencies` 注入，测试可直接用替身锁行为；
//  生产装配在 MacOpenFileCoordinator.swift。
//

import Foundation

// MARK: - 计划

/// 一次「打开文件」事件的决策结果。
enum MacOpenFilePlan: Equatable {
    /// 已在库：按 stableId 直接加载并播放。
    case play(stableId: String)
    /// 不在库：走现有导入流程，索引完成后播放。
    case importThenPlay
    /// 非音频/非文件：忽略。
    case reject(MacOpenFileRejection)
}

/// 打开事件被拒的原因（进 scan.log，字面量由单测锁定）。
enum MacOpenFileRejection: String, Equatable {
    case notFileURL
    case unsupportedFormat
}

/// 一次打开事件的最终结果（供日志与单测断言）。
enum MacOpenFileOutcome: Equatable {
    case playedInLibrary
    case importedAndPlayed
    /// 已导入但索引还没收录（本轮不播；曲库扫描完成后用户可在库里看到）。
    case importedButNotIndexed
    /// 同一次会话里已经在处理/已处理过同一文件。
    case duplicate
    case rejected(MacOpenFileRejection)
}

enum MacOpenFilePlanner {
    /// 查库用的路径：绝对路径标准化（消解 `..`、折叠重复分隔符、去尾斜杠）。
    ///
    /// 不做 `resolvingSymlinksInPath`：库内路径（DB 行）同样是标准化的绝对路径、
    /// 不解析符号链接；这里解析反而会让 `/tmp/...` → `/private/tmp/...` 这类
    /// 同一文件两种拼法对不上。DB 侧 `getTrack(byPath:)` 另有多形态兜底。
    static func lookupPath(for url: URL) -> String? {
        guard url.isFileURL else { return nil }
        return url.standardizedFileURL.path
    }

    /// 决策：先判文件/格式，再按归一化路径查库。
    static func plan(
        for url: URL,
        isSupported: (URL) -> Bool,
        lookupStableId: (String) -> String?
    ) -> MacOpenFilePlan {
        guard let path = lookupPath(for: url) else { return .reject(.notFileURL) }
        guard isSupported(url) else { return .reject(.unsupportedFormat) }
        if let stableId = lookupStableId(path) {
            return .play(stableId: stableId)
        }
        return .importThenPlay
    }
}

// MARK: - 执行状态机

/// 打开事件的执行器：去重 → （必要时）导入 → 等索引 → 播放。
///
/// 去重口径：
///  - `activePaths`：正在处理的同一文件（同一事件被 onOpenURL 与 AppKit 双通道投递时）
///  - `resolved`：本会话已播过的文件 → 再次打开直接播，不查库、不导入
///  - `recentlyImported`：已导入但索引尚未收录 → 宽限期内不重复导入（否则会复制第二份）
@MainActor
final class MacOpenFileSession {
    struct Dependencies {
        /// 扩展名白名单（生产 = `MacImportNaming.isImportable`）。
        var isSupported: (URL) -> Bool
        /// 按已归一化的绝对路径查库；命中返回 stableId。
        var lookupStableId: (String) -> String?
        /// 导入文件（生产 = `MacImportService.importFiles`；返回后应已触发重扫）。
        var importFiles: ([URL]) async -> Void
        /// 播放（生产 = 查库 + `AppCoordinator.playTrack` + 主窗前置）。
        var play: (String) async -> Void
        /// 导入开始提示（生产 = post `.libraryImportStarted`）。
        var willImport: (URL) -> Void
        /// 导入前等待曲库初始化完成（生产 = 轮询 `AppCoordinator.isInitialized`）。
        var prepare: () async -> Void
        /// 导入后等索引的轮询次数与间隔（测试置 1 次 / 0 间隔）。
        var indexPollAttempts: Int = 50
        var indexPollDelayNanoseconds: UInt64 = 200_000_000
        /// 宽限窗口：刚导入未收录期间再次打开不重复导入。
        var importGraceInterval: TimeInterval = 300
        var now: () -> Date = Date.init
    }

    private let dependencies: Dependencies
    private var activePaths: Set<String> = []
    private var resolved: [String: String] = [:]
    private var recentlyImported: [String: Date] = [:]
    private var didPrepare = false

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    /// 处理一批打开事件（顺序执行；同一文件只处理一次）。
    @discardableResult
    func open(_ urls: [URL]) async -> [MacOpenFileOutcome] {
        guard !urls.isEmpty else { return [] }
        if !didPrepare {
            didPrepare = true
            await dependencies.prepare()
        }

        var outcomes: [MacOpenFileOutcome] = []
        for url in urls {
            outcomes.append(await openOne(url))
        }
        pruneImportGrace()
        return outcomes
    }

    private func openOne(_ url: URL) async -> MacOpenFileOutcome {
        let plan = MacOpenFilePlanner.plan(
            for: url,
            isSupported: dependencies.isSupported,
            lookupStableId: dependencies.lookupStableId
        )

        switch plan {
        case let .reject(reason):
            return .rejected(reason)

        case let .play(stableId):
            guard let path = MacOpenFilePlanner.lookupPath(for: url) else {
                return .rejected(.notFileURL)
            }
            guard !activePaths.contains(path) else { return .duplicate }
            activePaths.insert(path)
            defer { activePaths.remove(path) }
            resolved[path] = stableId
            await dependencies.play(stableId)
            return .playedInLibrary

        case .importThenPlay:
            guard let path = MacOpenFilePlanner.lookupPath(for: url) else {
                return .rejected(.notFileURL)
            }
            if let stableId = resolved[path] {
                await dependencies.play(stableId)
                return .playedInLibrary
            }
            guard !activePaths.contains(path) else { return .duplicate }
            activePaths.insert(path)
            defer { activePaths.remove(path) }

            // 刚导入过但还没被索引收录：不重复导入（重复复制 = 库内出现第二份文件）。
            let alreadyImported = recentlyImported[path].map {
                dependencies.now().timeIntervalSince($0) < dependencies.importGraceInterval
            } ?? false

            if !alreadyImported {
                dependencies.willImport(url)
                await dependencies.importFiles([url])
                recentlyImported[path] = dependencies.now()
            }

            if let stableId = await waitForIndexedStableId(path) {
                resolved[path] = stableId
                recentlyImported[path] = nil
                await dependencies.play(stableId)
                return .importedAndPlayed
            }
            return .importedButNotIndexed
        }
    }

    /// 导入后等索引：轮询查库（导入 → 重扫 → 入库是异步链路）。
    private func waitForIndexedStableId(_ path: String) async -> String? {
        let attempts = max(1, dependencies.indexPollAttempts)
        for attempt in 0 ..< attempts {
            if let stableId = dependencies.lookupStableId(path) {
                return stableId
            }
            if attempt < attempts - 1, dependencies.indexPollDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: dependencies.indexPollDelayNanoseconds)
            }
        }
        return nil
    }

    private func pruneImportGrace() {
        let now = dependencies.now()
        let interval = dependencies.importGraceInterval
        recentlyImported = recentlyImported.filter { now.timeIntervalSince($0.value) < interval }
    }
}
