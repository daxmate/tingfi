//
//  CueLibraryScanner.swift
//  TingFi
//
//  CUE 分轨的扫描侧：发现 cue 文件 → 解析 → 把 cue 引用的整轨文件从普通单曲
//  入库里排除 → 把 cue 曲目展开成虚拟曲目写库 → 剪掉过期虚拟行。
//
//  口径（B2 CUE 分轨，2026-12-08 用户拍板）：
//  · 不切文件：整轨音频 + 同目录 cue → cue 曲目入库，整轨本身不再作为单曲入库。
//  · 重扫幂等：stableId = cue 相对路径 + 轨道号，重复扫描只更新不重复；
//    cue 被删 / 曲目数变少时由 prune 清掉对应虚拟行（不会留孤儿）。
//  · cue 里的曲目元数据（标题/艺人/专辑/音轨号/时长）优先于文件标签；
//    技术参数（采样率/位深/声道）与文件时长取整轨文件本身。
//

import Foundation

/// 一条已解析且能落到磁盘上的 cue 曲目。
struct ResolvedCueTrack: Equatable {
    let entry: CueTrack
    let fileURL: URL
}

/// 一份 cue + 它引用到的（存在的）整轨文件。
struct CueScanSheet: Equatable {
    let cueURL: URL
    let sheet: CueSheet
    let tracks: [ResolvedCueTrack]
}

/// 一轮扫描的 cue 计划。
struct CueScanPlan: Equatable {
    var sheets: [CueScanSheet] = []
    /// 被 cue 引用的整轨文件（标准化文件系统路径）：这些文件不按单曲入库。
    var referencedAudioPaths: Set<String> = []

    var allCueURLs: [URL] { sheets.map(\.cueURL) }
}

enum CueLibraryScanner {
    static let cueExtension = "cue"

    // MARK: - 发现

    /// 扫描目录下的 .cue 文件（隐藏项 / 改名备份目录跳过；recursive=false 只看第一层）。
    static func cueFiles(
        in root: URL,
        recursive: Bool,
        fileManager: FileManager = .default
    ) -> [URL] {
        var result: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]

        if recursive {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else { return [] }
            for case let url as URL in enumerator {
                if LibraryFileNaming.isRenameBackupPathComponent(url.lastPathComponent) {
                    enumerator.skipDescendants()
                    continue
                }
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile == true else { continue }
                if url.pathExtension.lowercased() == cueExtension {
                    result.append(url)
                }
            }
        } else {
            let entries = (try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in entries {
                if LibraryFileNaming.isRenameBackupPathComponent(url.lastPathComponent) { continue }
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile == true else { continue }
                if url.pathExtension.lowercased() == cueExtension {
                    result.append(url)
                }
            }
        }

        // 确定性顺序：同一目录状态每次扫描产出同一计划（便于测试与日志对读）。
        return result.sorted { $0.path < $1.path }
    }

    // MARK: - 计划（纯逻辑 + 可注入 IO 缝）

    /// 解析所有 cue 并生成扫描计划。
    ///
    /// - Parameters:
    ///   - fileExists: 存在性判定缝（测试注入；生产 = FileManager）。
    ///   - readData: cue 字节读取缝（测试注入；生产 = Data(contentsOf:)）。
    static func makePlan(
        cueFiles: [URL],
        enabledExtensions: [String],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        readData: (URL) -> Data? = { try? Data(contentsOf: $0) }
    ) -> CueScanPlan {
        var plan = CueScanPlan()

        for cueURL in cueFiles {
            guard let data = readData(cueURL) else {
                AppLog.warn(.general, "⚠️ CUE: 读取失败，跳过 \(cueURL.lastPathComponent)")
                continue
            }
            let sheet: CueSheet
            do {
                sheet = try CueSheetParser.parse(data: data)
            } catch {
                AppLog.warn(.general, "⚠️ CUE: 解析失败，跳过 \(cueURL.lastPathComponent)：\(error.localizedDescription)")
                continue
            }

            var resolved: [ResolvedCueTrack] = []
            var seen: Set<Int> = []
            for entry in sheet.tracks {
                let fileURL = audioFileURL(for: entry.file, cueURL: cueURL)
                let path = fileURL.standardizedFileURL.path
                guard !seen.contains(entry.number) else { continue }
                seen.insert(entry.number)
                guard enabledExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
                guard fileExists(path) else {
                    AppLog.warn(.general, "⚠️ CUE: 引用的音频不存在，跳过曲目 \(entry.number)（\(entry.file)）")
                    continue
                }
                resolved.append(ResolvedCueTrack(entry: entry, fileURL: fileURL))
            }

            guard !resolved.isEmpty else {
                AppLog.warn(.general, "⚠️ CUE: 无可用曲目，跳过 \(cueURL.lastPathComponent)")
                continue
            }

            plan.sheets.append(CueScanSheet(cueURL: cueURL, sheet: sheet, tracks: resolved))
            for track in resolved {
                plan.referencedAudioPaths.insert(track.fileURL.standardizedFileURL.path)
            }
        }

        return plan
    }

    /// 普通单曲待入库清单：剔除被 cue 引用的整轨文件（唯一过滤口径，iOS/macOS 共用）。
    static func audioFilesToIndex(_ files: [URL], excluding plan: CueScanPlan) -> [URL] {
        guard !plan.referencedAudioPaths.isEmpty else { return files }
        return files.filter { !plan.referencedAudioPaths.contains($0.standardizedFileURL.path) }
    }

    /// FILE 值 → 绝对 URL：相对路径按 cue 所在目录解析；绝对路径原样。
    static func audioFileURL(for file: String, cueURL: URL) -> URL {
        let trimmed = file.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        return cueURL.deletingLastPathComponent().appendingPathComponent(trimmed)
    }
}
