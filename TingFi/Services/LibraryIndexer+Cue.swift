//
//  LibraryIndexer+Cue.swift
//  TingFi
//
//  扫描链路的 CUE 接线（iOS / macOS 共用）：
//  · 扫描前：发现目录里的 .cue，解析成虚拟曲目计划，并给出「被 cue 引用的整轨文件」；
//    这些文件从普通单曲入库里排除（不切文件、不重复入库）。
//  · 扫描中：按计划把 cue 曲目写库（CueLibraryIndexer）。
//  · 扫描后：清理 cue 文件已消失 / 曲目数变少留下的虚拟行。
//

import Foundation

extension LibraryIndexer {
    /// 单根目录的 cue 计划（发现 + 解析 + 存在性过滤）。目录枚举放后台队列。
    nonisolated func cueScanPlan(in root: URL, recursive: Bool) async -> CueScanPlan {
        let enabled = MusicDirectoryScanner.enabledExtensions(from: DeleteSettings.load())
        return await Task.detached(priority: .utility) {
            let files = CueLibraryScanner.cueFiles(in: root, recursive: recursive)
            guard !files.isEmpty else { return CueScanPlan() }
            return CueLibraryScanner.makePlan(cueFiles: files, enabledExtensions: enabled)
        }.value
    }

    /// 多根目录（macOS 多音乐文件夹）合并后的 cue 计划。
    nonisolated func cueScanPlan(inFolders roots: [URL]) async -> CueScanPlan {
        var merged = CueScanPlan()
        for root in roots {
            let plan = await cueScanPlan(in: root, recursive: true)
            merged.sheets.append(contentsOf: plan.sheets)
            merged.referencedAudioPaths.formUnion(plan.referencedAudioPaths)
        }
        return merged
    }

    /// 全部 cue 写库；返回是否发生了改动（供调用方决定刷新通知）。
    @discardableResult
    func indexCueSheets(_ plan: CueScanPlan) async -> Bool {
        guard !plan.sheets.isEmpty else { return false }
        let indexer = CueLibraryIndexer(databaseManager: databaseManager)
        var changed = false

        for scan in plan.sheets {
            if Task.isCancelled { break }
            let result = await indexer.index(scan)
            if result.changedAnything {
                changed = true
                hasPendingLibraryRefresh = true
            }
            if !result.newTracks.isEmpty {
                for track in result.newTracks {
                    tracksFound += 1
                    NotificationCenter.default.post(name: .trackFound, object: track)
                }
            }
            // 升级清理：同一整轨文件此前作为普通单曲入过库 → 现在由 cue 接管。
            let storedPaths = Set(scan.tracks.map {
                LibraryRoot.storedPath(for: $0.fileURL)
            })
            do {
                let removed = try databaseManager.deleteWholeFileTracks(atStoredPaths: Array(storedPaths))
                if removed > 0 {
                    changed = true
                    hasPendingLibraryRefresh = true
                    AppLog.info(.general, "🧹 CUE: 移除被 cue 接管的整轨单曲行 \(removed) 条")
                }
            } catch {
                AppLog.warn(.general, "⚠️ CUE: 清理整轨单曲行失败：\(error)")
            }
        }
        return changed
    }

    /// cue 文件已不在磁盘：删掉它展开出的全部虚拟行。
    /// - Parameter scannedRoots: 本轮成功扫描的根；空 = 不判定（避免误删）。
    func pruneVanishedCueTracks(scannedRoots: [URL]) async {
        guard !scannedRoots.isEmpty else { return }
        let roots = scannedRoots.map(\.standardizedFileURL)
        do {
            var removed = 0
            for cuePath in try databaseManager.cueSourcePaths() {
                let url = LibraryRoot.absoluteURL(forStoredPath: cuePath).standardizedFileURL
                guard isInsideAnyRoot(url, roots: roots) else { continue }
                guard !FileManager.default.fileExists(atPath: url.path) else { continue }
                let count = try databaseManager.deleteCueTracks(cueSourcePath: cuePath)
                removed += count
                if count > 0 {
                    AppLog.info(.general, "🧹 CUE: cue 已删除，移除虚拟曲目 \(count) 条（\(cuePath)）")
                }
            }
            if removed > 0 {
                hasPendingLibraryRefresh = true
            }
        } catch {
            AppLog.warn(.general, "⚠️ CUE: 清理已删除 cue 的虚拟曲目失败：\(error)")
        }
    }

    /// 是否落在任一扫描根之内（只做路径前缀判定，不 stat）。
    private func isInsideAnyRoot(_ url: URL, roots: [URL]) -> Bool {
        roots.contains { root in
            let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
            return url.path == root.path || url.path.hasPrefix(base)
        }
    }
}
