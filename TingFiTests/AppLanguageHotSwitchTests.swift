//
//  AppLanguageHotSwitchTests.swift
//  TingFiTests
//
//  设置 → 外观 → 语言：切换热生效的解析层单测（2026-11-16）。
//
//  为什么需要它：`Localized` 从 static let 改成 static var 后，语言不再在首次
//  求值时冻结；但「改了 property 却不查 lproj Bundle」这类回归，单测看不见 UI，
//  只能把解析路径钉死：
//  - 选了具体语言 → 文案来自该语言 lproj 的 Bundle（不重启即切换）
//  - 跟随系统 → 按系统语言偏好实时解析 lproj 语言码（不回退启动期缓存的 `NSLocalizedString`）
//  - 该语言缺 key → 回退 `NSLocalizedString`
//  - `Localized` 条目必须保持计算属性（static let 会冻结首次解析的语言）
//
//  测试纪律：**不写 `UserDefaults.standard`**（测试宿主 = App 域，其它套件并行跑，
//  改全局语言会让别处断言忽然变成日语）。语言选择 → Bundle 的映射用
//  `AppLanguageResources.localizedString(forKey:languageCode:)` 直接覆盖；
//  「当前选择」到 UserDefaults 的读写由端到端 harness 验证（见任务报告）。
//

import Foundation
import Testing

@testable import TingFi
@Suite("语言热切换（按 App 内选择的 lproj Bundle 解析）")
struct AppLanguageHotSwitchTests {
    @Test("同一 key 在不同语言 Bundle 下解析出对应文案（不重启即切换）")
    func resolvesPerLanguageBundle() {
        #expect(AppLanguageResources.localizedString(forKey: "playlists", languageCode: "ja") == "プレイリスト")
        #expect(AppLanguageResources.localizedString(forKey: "playlists", languageCode: "en") == "Playlists")
        #expect(AppLanguageResources.localizedString(forKey: "playlists", languageCode: "zh-Hans") == "播放列表")
        #expect(AppLanguageResources.localizedString(forKey: "language", languageCode: "ja") == "言語")
        #expect(AppLanguageResources.localizedString(forKey: "language", languageCode: "en") == "Language")
        #expect(AppLanguageResources.localizedString(forKey: "language_follow_system", languageCode: "ko") == "시스템 설정 따르기")
    }

    @Test("无语言码 / 缺 key 都回退 nil（调用方走 NSLocalizedString）")
    func fallbackPaths() {
        #expect(AppLanguageResources.localizedString(forKey: "playlists", languageCode: nil) == nil)
        #expect(AppLanguageResources.localizedString(forKey: "definitely_missing_key_xyz", languageCode: "ja") == nil)
    }

    @Test("跟随系统：按系统语言偏好实时解析出可用 lproj 语言码（纯函数）")
    func resolvesSystemLanguageCode() {
        // 可用码来自 AppLanguage 非 system 项，与 8 个 lproj 一致
        #expect(AppLanguage.availableLanguageCodes == ["en", "zh-Hans", "zh-Hant", "ja", "ko", "fr", "ru", "es"])

        #expect(AppLanguage.resolvedLanguageCode(preferredLanguages: ["zh-Hans-CN", "zh-Hant-CN", "ja-CN"]) == "zh-Hans")
        #expect(AppLanguage.resolvedLanguageCode(preferredLanguages: ["zh-Hant-TW"]) == "zh-Hant")
        #expect(AppLanguage.resolvedLanguageCode(preferredLanguages: ["en-US"]) == "en")
        #expect(AppLanguage.resolvedLanguageCode(preferredLanguages: ["ja-CN"]) == "ja")
        // 未知语言：实测 Bundle.preferredLocalizations(from:forPreferences:) 回退到开发语言 en
        #expect(AppLanguage.resolvedLanguageCode(preferredLanguages: ["de-DE"]) == "en")

        // 解析出的语言码直接喂给 lproj Bundle：简体中文系统 → 中文文案
        let systemCode = AppLanguage.resolvedLanguageCode(preferredLanguages: ["zh-Hans-CN", "zh-Hant-CN", "ja-CN"])
        #expect(AppLanguageResources.localizedString(forKey: "playlists", languageCode: systemCode) == "播放列表")
    }

    @Test("8 个 lproj 都有新增的 language / language_follow_system 文案，且互不相同")
    func newKeysExistInAllLocales() {
        let codes = ["en", "zh-Hans", "zh-Hant", "fr", "ru", "ja", "ko", "es"]
        let languageTitles = codes.compactMap {
            AppLanguageResources.localizedString(forKey: "language", languageCode: $0)
        }
        let followTitles = codes.compactMap {
            AppLanguageResources.localizedString(forKey: "language_follow_system", languageCode: $0)
        }
        #expect(languageTitles.count == codes.count, "有 lproj 缺 language 这条文案")
        #expect(followTitles.count == codes.count, "有 lproj 缺 language_follow_system 这条文案")
        #expect(Set(languageTitles).count == codes.count, "各语 language 文案不该相同：\(languageTitles)")
        #expect(Set(followTitles).count == codes.count, "各语 language_follow_system 文案不该相同：\(followTitles)")
    }

    @Test("语言目录：跟随系统存空字符串，具体语言存语言码")
    func storageMapping() {
        #expect(AppLanguage.allCases.count == 9)
        #expect(AppLanguage.system.storageValue.isEmpty)
        #expect(AppLanguage.zhHans.storageValue == "zh-Hans")
        #expect(AppLanguage.zhHant.storageValue == "zh-Hant")
        #expect(AppLanguage(rawValue: "") == nil)
        #expect(AppLanguage(rawValue: "zh-Hans") == .zhHans)
        #expect(AppLanguage.allCases.contains(AppLanguage.current))
    }

    @Test("`Localized` 条目必须是计算属性，且 `String.localized` 必须走 App 语言 Bundle")
    func localizationHelperKeepsHotSwitchShape() throws {
        let source = try helperSource()
        let frozen = source
            .split(separator: "\n")
            .filter { $0.contains("static let ") && $0.contains(".localized") }
        #expect(frozen.isEmpty, "Localized 里出现 static let ... .localized（语言会冻结）：\(frozen)")

        // 桥接层：String.localized 必须查 App 语言 Bundle，否则「选了语言也不生效」
        #expect(source.contains("AppLanguageResources.localizedString("), "String.localized 不再走 App 语言 Bundle")
        #expect(source.contains("AppLanguage.resolvedCode"), "String.localized 不再读当前语言选择")
    }

    // MARK: - 形状守卫：禁止绕过 String.localized

    /// 回归守卫：UI / 服务代码里再出现 `NSLocalizedString(` = 只跟随系统语言、绕过 App 内语言热切换
    /// （系统中文 + App 内英文时这些位置照样显示中文）。唯一允许处是 `String.localized` 自己的回退实现。
    @Test("TingFi 源码除本地化桥接层外不得出现 NSLocalizedString（只跟随系统语言）")
    func noRawNSLocalizedStringOutsideBridge() throws {
        let sources = try appSourceFiles()
        #expect(sources.count >= 100, "只扫到 \(sources.count) 个 TingFi 源码，扫描根路径可能不对（防空扫描假绿）")

        let allowed: Set<String> = [
            "TingFi/Helpers/LocalizationHelper.swift",
            "TingFi/Helpers/AppLanguage.swift",
        ]
        var offenders: [String] = []
        for file in sources where !allowed.contains(file.path) {
            // 绝大多数文件里连这个子串都没有，直接跳过；剥注释只对疑似命中的文件做。
            guard file.source.contains("NSLocalizedString") else { continue }
            let hits = stripComments(file.source).components(separatedBy: "NSLocalizedString(").count - 1
            if hits > 0 {
                offenders.append("\(file.path)（\(hits) 处）")
            }
        }
        #expect(
            offenders.isEmpty,
            "UI/服务代码必须用 String.localized，NSLocalizedString 只跟随系统语言，不会跟随 App 内语言选择：\(offenders)"
        )
    }

    /// TingFi/**/*.swift 全部源码（路径相对仓库根），用于形状守卫扫描。
    private func appSourceFiles() throws -> [(path: String, source: String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appRoot = root.appendingPathComponent("TingFi")
        guard let walker = FileManager.default.enumerator(at: appRoot, includingPropertiesForKeys: nil) else {
            return []
        }

        let prefix = root.standardizedFileURL.path + "/"
        var files: [(path: String, source: String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let path = url.standardizedFileURL.path.replacingOccurrences(of: prefix, with: "")
            files.append((path: path, source: try String(contentsOf: url, encoding: .utf8)))
        }
        return files.sorted { $0.path < $1.path }
    }

    /// 剥掉 `//` 行注释与 `/* */` 块注释（支持嵌套），其余原样保留：
    /// 注释里的 `NSLocalizedString` 不算违规，字符串里的 `//`（URL 等）也不会被误当注释。
    private func stripComments(_ source: String) -> String {
        let chars = Array(source)
        var out = String()
        out.reserveCapacity(chars.count)
        var index = 0
        var blockDepth = 0
        var inLineComment = false
        var inString = false
        var inMultilineString = false
        var escaping = false

        while index < chars.count {
            let char = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let afterNext: Character? = index + 2 < chars.count ? chars[index + 2] : nil

            if inLineComment {
                if char == "\n" {
                    inLineComment = false
                    out.append(char)
                }
                index += 1
                continue
            }

            if blockDepth > 0 {
                if char == "*", next == "/" {
                    blockDepth -= 1
                    index += 2
                } else if char == "/", next == "*" {
                    blockDepth += 1
                    index += 2
                } else {
                    index += 1
                }
                continue
            }

            if inMultilineString {
                if char == "\"", next == "\"", afterNext == "\"" {
                    inMultilineString = false
                    index += 3
                } else {
                    index += 1
                }
                continue
            }

            if inString {
                out.append(char)
                if escaping {
                    escaping = false
                } else if char == "\\" {
                    escaping = true
                } else if char == "\"" {
                    inString = false
                }
                index += 1
                continue
            }

            if char == "/", next == "/" {
                inLineComment = true
                index += 2
                continue
            }
            if char == "/", next == "*" {
                blockDepth = 1
                index += 2
                continue
            }
            if char == "\"", next == "\"", afterNext == "\"" {
                inMultilineString = true
                index += 3
                continue
            }
            if char == "\"" {
                inString = true
                out.append(char)
                index += 1
                continue
            }
            out.append(char)
            index += 1
        }
        return out
    }

    private func helperSource() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TingFi/Helpers/LocalizationHelper.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }
}
