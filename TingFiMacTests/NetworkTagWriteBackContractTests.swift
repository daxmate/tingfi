//
//  NetworkTagWriteBackContractTests.swift
//  TingFiMacTests
//
//  网络曲库 · 主曲库写回形状契约（2026-12-22）：
//  编辑器保存只能经 TagEditorSaveRouteResolver 分流 + TagEditorWriteBack 唯一入口，
//  MacTagEditorView* 不得直接调用 TagWriterService.writeTags（网络曲目不能走本地直写）。
//

import Foundation
import Testing

struct NetworkTagWriteBackContractTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func stripComments(_ source: String) -> String {
        var result = source
        result = result.replacingOccurrences(
            of: "/\\*[\\s\\S]*?\\*/",
            with: "",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?m)//.*$",
            with: "",
            options: .regularExpression
        )
        return result
    }

    private func swiftFiles(under directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append(url)
        }
        return files
    }

    @Test("形状守卫：TagWriterService.writeTags 调用点白名单稳定，编辑器文件零直调")
    func directTagWriterCallSitesAreWhitelisted() throws {
        let root = repoRoot
        let sourceRoot = root.appendingPathComponent("TingFi")
        let files = try swiftFiles(under: sourceRoot)
        var callCounts: [String: Int] = [:]
        for file in files {
            let rel = String(file.path.dropFirst(root.path.count + 1))
            let source = try String(contentsOf: file, encoding: .utf8)
            let stripped = stripComments(source)
            let count = stripped.components(separatedBy: "TagWriterService.writeTags(").count - 1
            if count > 0 {
                callCounts[rel] = count
            }
        }
        let allowed: Set<String> = [
            "TingFi/Services/AlbumCoverSearchService.swift",
            "TingFi/Services/ScrapeBatchService.swift",
            "TingFi/Services/MacAutoScrapeService.swift",
            "TingFi/Services/WebDAV/WebDAVScrapeService.swift",
            "TingFi/Services/TagEditorWriteBack.swift",
        ]
        #expect(Set(callCounts.keys) == allowed)
        #expect(callCounts["TingFi/Services/TagEditorWriteBack.swift"] == 1)

        // 编辑器视图文件（含分片）不得直调 TagWriterService
        for file in files {
            let rel = String(file.path.dropFirst(root.path.count + 1))
            guard rel.hasPrefix("TingFi/Mac/MacTagEditorView") else { continue }
            let source = stripComments(try String(contentsOf: file, encoding: .utf8))
            #expect(!source.contains("TagWriterService.writeTags("), "direct TagWriter call in \(rel)")
        }
    }

    @Test("形状守卫：编辑器保存按分流结果分派到本地 / WebDAV / SMB 三条路径")
    func editorSaveDispatchesByRoute() throws {
        let root = repoRoot
        let renameSave = try String(
            contentsOf: root.appendingPathComponent("TingFi/Mac/MacTagEditorView+RenameSave.swift"),
            encoding: .utf8
        )
        #expect(renameSave.contains("TagEditorSaveRouteResolver.resolve(track: track)"))
        #expect(renameSave.contains("case .local:"))
        #expect(renameSave.contains("case .webdav(let target):"))
        #expect(renameSave.contains("case .smb(let target):"))
        #expect(renameSave.contains("TagEditorWriteBack.performWebDAV("))
        #expect(renameSave.contains("TagEditorWriteBack.performSMB("))

        let routeSource = try String(
            contentsOf: root.appendingPathComponent("TingFi/Services/TagEditorSaveRoute.swift"),
            encoding: .utf8
        )
        #expect(routeSource.contains("TagEditorSaveRouteResolver"))
        #expect(routeSource.contains("case webdav("))
        #expect(routeSource.contains("case smb("))
        #expect(routeSource.contains("case unsupported("))
    }

    private func strippedSource(_ relativePath: String) throws -> String {
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
        return stripComments(source)
    }

    private func occurrences(_ needle: String, in source: String) -> Int {
        source.components(separatedBy: needle).count - 1
    }

    @Test("形状守卫：网络写回成功后统一经 NetworkTagWriteRefresh 唯一入口刷新")
    func networkWriteBackUsesSingleRefreshEntry() throws {
        let entryPath = "TingFi/Services/NetworkTagWriteRefresh.swift"
        let entry = try strippedSource(entryPath)
        #expect(entry.contains("static func refreshAfterWriteBack("))
        #expect(entry.contains("refreshMetadataAndReturnPlayableTrack("))
        #expect(entry.contains("forceRefreshArtwork(for:"))
        #expect(entry.contains("RemoteEmbeddedArtworkService.shared.invalidate(stableId: oldStableId)"))
        #expect(entry.contains(".libraryNeedsRefresh"))

        let tagEditorPath = "TingFi/Services/TagEditorWriteBack.swift"
        let tagEditor = try strippedSource(tagEditorPath)
        #expect(occurrences("NetworkTagWriteRefresh.refreshAfterWriteBack(", in: tagEditor) == 2)

        let browserPath = "TingFi/Services/WebDAV/WebDAVBrowserModel.swift"
        let browser = try strippedSource(browserPath)
        #expect(browser.contains("NetworkTagWriteRefresh.refreshAfterWriteBack("))

        // 禁止消费点自行再拼装「写回后刷新」（白名单只留入口本身）
        let consumers = [
            tagEditorPath,
            browserPath,
            "TingFi/Mac/MacTagEditorView+RenameSave.swift",
            "TingFi/Services/WebDAV/WebDAVScrapeService.swift",
        ]
        for rel in consumers {
            let code = try strippedSource(rel)
            #expect(!code.contains("forceRefreshArtwork("), "direct forceRefreshArtwork in \(rel)")
            #expect(
                !code.contains("NotificationCenter.default.post(name: .libraryNeedsRefresh"),
                "direct libraryNeedsRefresh post in \(rel)"
            )
        }
        #expect(!tagEditor.contains("refreshMetadataAndReturnPlayableTrack("))
        #expect(!browser.contains("refreshMetadataAndReturnPlayableTrack("))

        // 网络服务目录内不得再有直接 post 列表刷新（入库扫描也走唯一通知出口）
        let networkDirs = [
            repoRoot.appendingPathComponent("TingFi/Services/WebDAV"),
            repoRoot.appendingPathComponent("TingFi/Services/SMB"),
        ]
        for dir in networkDirs {
            for file in try swiftFiles(under: dir) {
                let rel = String(file.path.dropFirst(repoRoot.path.count + 1))
                let code = stripComments(try String(contentsOf: file, encoding: .utf8))
                #expect(
                    !code.contains("NotificationCenter.default.post(name: .libraryNeedsRefresh"),
                    "direct libraryNeedsRefresh post in \(rel)"
                )
            }
        }
    }
}
