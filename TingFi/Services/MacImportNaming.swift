//  MacImportNaming.swift
//  TingFi
//
//  文件拖入导入的目标文件名决策纯逻辑（平台无关，可单测）。
//
//  对齐 web 版 useDragImport/import API 语义（2026-09-03 B 组调研）：
//  - 复制进曲库，不覆盖源文件
//  - 目标已存在同名 → 加后缀（web: 同名加后缀）
//  - 只收音频（非音频 skipped）
//

import Foundation

enum MacImportNaming {
    /// 拖入导入接受格式 = 引擎支持全集（web 版导入白名单独立静态的等价物；
    /// 不随「文件类型设置」裁剪——取消格式只影响扫描收录，不影响显式导入，
    /// 与 web useDragImport 静态白名单行为一致）。
    static func isImportable(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return LibraryAudioFormats.allSupported.contains(ext)
    }

    /// 导入拒绝原因：nil = 可导入。供导入循环写诊断日志、供单测锁定口径。
    static func rejectionReason(for url: URL) -> MacImportRejection? {
        guard url.isFileURL else { return .notFileURL }
        guard isImportable(url: url) else { return .unsupportedFormat }
        return nil
    }

    /// 目标目录里可用（不冲突）的最终 URL：已存在则 "name 2.ext"、递增。
    static func uniqueDestinationURL(in directory: URL, sourceName: String) -> URL {
        let base = (sourceName as NSString).deletingPathExtension
        let ext = (sourceName as NSString).pathExtension
        let fileManager = FileManager.default

        var candidate = directory.appendingPathComponent(sourceName)
        guard fileManager.fileExists(atPath: candidate.path) else {
            return candidate
        }

        var index = 2
        while true {
            let nameWithSuffix = ext.isEmpty
                ? "\(base) \(index)"
                : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(nameWithSuffix)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}

/// 导入被拒原因（rawValue 直接进 scan.log，单测锁定字面量）。
enum MacImportRejection: String {
    /// 非本地文件 URL（网络资源 / 未解析的拖入 item）
    case notFileURL

    /// 扩展名不在引擎支持白名单
    case unsupportedFormat
}

// MARK: - 拖入 URL 解析（Finder file:// 载荷 → 本地文件 URL）

/// 把拖入的 file:// 字符串 / 裸路径 / Data 解析成本地文件 URL。
///
/// Finder 的 `public.file-url` 载荷可能是 URL、NSURL、Data（UTF-8 的
/// `file:///...`）或 String。2026-12-07 用户拖入 .opus/.ogg 全部被跳过，
/// 根因：Data 分支用 `URL(fileURLWithPath:)` 处理 `file://` 字符串，拼出
/// `/private/tmp/file:///Users/...` 这类垃圾路径，扩展名白名单必然判失败。
///
/// 放在本文件（Services，双端编译）而不是 MacHelpers.swift：MacHelpers 是
/// TingFiMac target 专属，纯逻辑放那里无法被 TingFiTests 覆盖。
enum MacDropURLResolver {
    /// 字符串 → 本地文件 URL；空串 / 非文件 scheme → nil。
    ///
    /// - 含 scheme：先 `URL(string:)`，成功且 isFileURL 即返回；
    ///   失败（未转义空格/中文等）再手工剥 scheme 兜底。
    /// - 裸路径：先 percent-decode（Finder 可能给 `%20` 形态），再 fileURLWithPath。
    static func resolve(string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("file:") || trimmed.contains("://") {
            if let url = URL(string: trimmed), url.isFileURL {
                return url
            }
            return looseFileURL(from: trimmed)
        }

        let decoded = trimmed.removingPercentEncoding ?? trimmed
        return URL(fileURLWithPath: decoded)
    }

    /// 拖入 item（NSItemProvider.loadItem 的产物）→ 本地文件 URL。
    static func resolve(item: Any) -> URL? {
        switch item {
        case let url as URL:
            return url.isFileURL ? url : nil
        case let data as Data:
            guard let string = String(data: data, encoding: .utf8) else { return nil }
            return resolve(string: string)
        case let string as String:
            return resolve(string: string)
        default:
            return nil
        }
    }

    /// `URL(string:)` 拒绝的 file URL 兜底：剥 `file://`（含 localhost）后解码路径。
    private static func looseFileURL(from string: String) -> URL? {
        guard string.hasPrefix("file:") else { return nil }
        var rest = String(string.dropFirst("file:".count))
        if rest.hasPrefix("//") {
            rest = String(rest.dropFirst(2))
            if rest == "localhost" || rest.hasPrefix("localhost/") {
                rest = String(rest.dropFirst("localhost".count))
            }
        }
        guard rest.hasPrefix("/") else { return nil }
        let decoded = rest.removingPercentEncoding ?? rest
        return URL(fileURLWithPath: decoded)
    }
}
