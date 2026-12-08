//
//  ShareViewController.swift
//  Share
//
//  Created by CLQ on 10/09/2025.
//

import Social
import UIKit
import UniformTypeIdentifiers

class ShareViewController: SLComposeServiceViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        processAudioFiles()
    }

    override func isContentValid() -> Bool {
        return true
    }

    override func didSelectPost() {
        completeRequest()
    }

    private func processAudioFiles() {
        guard let extensionContext = extensionContext,
              let inputItems = extensionContext.inputItems as? [NSExtensionItem] else {
            print("❌ No extension context or input items")
            completeRequest()
            return
        }

        print("📋 Processing \(inputItems.count) input items")

        let group = DispatchGroup()

        for (itemIndex, inputItem) in inputItems.enumerated() {
            guard let attachments = inputItem.attachments else {
                print("⚠️ Input item \(itemIndex) has no attachments")
                continue
            }

            print("📎 Input item \(itemIndex) has \(attachments.count) attachments")

            for (attachmentIndex, attachment) in attachments.enumerated() {
                print("🔍 Processing attachment \(itemIndex).\(attachmentIndex)")

                // Log what types this attachment supports
                let supportedTypes = attachment.registeredTypeIdentifiers
                print("📋 Supported types: \(supportedTypes)")

                if isAudioFile(attachment) {
                    print("🎵 Detected audio file at attachment \(itemIndex).\(attachmentIndex)")
                    group.enter()
                    copyAudioFile(attachment) {
                        group.leave()
                    }
                } else if isFolder(attachment) {
                    print("📁 Detected folder at attachment \(itemIndex).\(attachmentIndex)")
                    group.enter()
                    processFolderContents(attachment) {
                        group.leave()
                    }
                } else {
                    print("❓ Unknown attachment type at \(itemIndex).\(attachmentIndex)")
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            print("✅ All attachments processed, completing request")
            self?.completeRequest()
        }
    }

    /// 分享扩展接收的音频扩展名，与主 App `LibraryAudioFormats.allSupported` 一致
    /// （mp3 / flac / m4a / wav / ogg / aac / opus / dsf / dff / ape）。
    /// 白名单只在这里声明一次，文件夹递归扫描与单文件判定共用。
    /// ape 自 2026-12-09 补入：主 App 白名单随 CUE 分轨放开，分享扩展需同步，
    /// 否则整轨 ape 无法从「分享」进曲库（B2 遗留项）。
    private static let sharedAudioExtensions = [
        "mp3", "flac", "m4a", "wav", "ogg", "aac", "opus", "dsf", "dff", "ape",
    ]

    /// 音频类型标识符：按 UTType 解析，不做文件名字符串比对。
    ///
    /// 系统未注册的容器（ogg / opus / dsf / dff 等）用 `.audio` 兜底的动态类型占位，
    /// 具体类型在前、`public.audio` 在最后，加载时优先取具体类型。
    private static let audioTypeIdentifiers: [String] = {
        var identifiers: [String] = []
        for fileExtension in sharedAudioExtensions {
            if let type = UTType(filenameExtension: fileExtension) {
                identifiers.append(type.identifier)
            } else if let dynamicType = UTType(
                tag: fileExtension,
                tagClass: .filenameExtension,
                conformingTo: .audio
            ) {
                identifiers.append(dynamicType.identifier)
            }
        }
        identifiers.append(UTType.audio.identifier)
        return identifiers
    }()

    /// 该 attachment 可用的音频类型标识符；非音频返回 nil。
    /// 顺序 = 具体类型 → `public.audio` → provider 自报的任意音频子类型。
    private func audioTypeIdentifier(for attachment: NSItemProvider) -> String? {
        if let typeIdentifier = Self.audioTypeIdentifiers.first(where: {
            attachment.hasItemConformingToTypeIdentifier($0)
        }) {
            return typeIdentifier
        }

        return attachment.registeredTypeIdentifiers.first { identifier in
            UTType(identifier)?.conforms(to: .audio) == true
        }
    }

    private func isAudioFile(_ attachment: NSItemProvider) -> Bool {
        audioTypeIdentifier(for: attachment) != nil
    }

    private func isFolder(_ attachment: NSItemProvider) -> Bool {
        let folderTypes = [
            UTType.folder.identifier,
            UTType.directory.identifier,
            "public.folder",
            "public.directory",
            UTType.fileURL.identifier, // Sometimes folders come as file URLs
        ]

        for type in folderTypes where attachment.hasItemConformingToTypeIdentifier(type) {
            return true
        }

        return false
    }

    private func copyAudioFile(_ attachment: NSItemProvider, completion: @escaping () -> Void) {
        guard let typeIdentifier = audioTypeIdentifier(for: attachment) else {
            completion()
            return
        }

        attachment.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { [weak self] (item, error) in
            defer { completion() }

            guard error == nil, let url = item as? URL else {
                print("Error loading audio file: \(error?.localizedDescription ?? "Unknown error")")
                return
            }

            self?.copyFileToSharedContainer(from: url)
        }
    }

    private func processFolderContents(_ attachment: NSItemProvider, completion: @escaping () -> Void) {
        // Try different type identifiers for folders
        let folderTypes = [
            UTType.folder.identifier,
            UTType.directory.identifier,
            "public.folder",
            "public.directory",
            UTType.fileURL.identifier,
        ]

        var foundType: String?
        for typeIdentifier in folderTypes where attachment.hasItemConformingToTypeIdentifier(typeIdentifier) {
            foundType = typeIdentifier
            print("🔍 Found folder type: \(typeIdentifier)")
            break
        }

        guard let typeIdentifier = foundType else {
            print("❌ No supported folder type found")
            completion()
            return
        }

        attachment.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { [weak self] (item, error) in
            defer { completion() }

            guard error == nil else {
                print("❌ Error loading folder: \(error?.localizedDescription ?? "Unknown error")")
                return
            }

            guard let folderURL = item as? URL else {
                print("❌ Item is not a URL: \(String(describing: item))")
                return
            }

            print("📁 Successfully loaded folder URL: \(folderURL.absoluteString)")
            print("📁 Folder path: \(folderURL.path)")
            print("📁 Processing folder: \(folderURL.lastPathComponent)")

            // Verify it's actually a directory
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory)

            if !exists {
                print("❌ Folder does not exist at path: \(folderURL.path)")
                return
            }

            if !isDirectory.boolValue {
                print("❌ Path is not a directory: \(folderURL.path)")
                // Maybe it's a single file, let's try to process it as such
                let fileExtension = folderURL.pathExtension.lowercased()
                if Self.sharedAudioExtensions.contains(fileExtension) {
                    print("🎵 Treating as single audio file: \(folderURL.lastPathComponent)")
                    self?.storeSharedURL(folderURL)
                }
                return
            }

            // Start accessing security-scoped resource
            let accessing = folderURL.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    folderURL.stopAccessingSecurityScopedResource()
                }
            }

            self?.processFolder(at: folderURL)
        }
    }

    private func processFolder(at folderURL: URL) {
        let supportedExtensions = Self.sharedAudioExtensions
        var audioFilesFound = 0

        do {
            let contents = try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isDirectoryKey], options: [])

            print("📂 Found \(contents.count) items in folder: \(folderURL.lastPathComponent)")

            for itemURL in contents {
                var isDirectory: ObjCBool = false
                FileManager.default.fileExists(atPath: itemURL.path, isDirectory: &isDirectory)

                if isDirectory.boolValue {
                    // Recursively process subdirectories
                    print("📁 Processing subfolder: \(itemURL.lastPathComponent)")
                    processFolder(at: itemURL)
                } else {
                    // Check if it's a supported audio file
                    let fileExtension = itemURL.pathExtension.lowercased()
                    if supportedExtensions.contains(fileExtension) {
                        print("🎵 Found audio file: \(itemURL.lastPathComponent)")

                        // Start accessing security-scoped resource for the individual file
                        let fileAccessing = itemURL.startAccessingSecurityScopedResource()
                        storeSharedURL(itemURL)
                        if fileAccessing {
                            itemURL.stopAccessingSecurityScopedResource()
                        }

                        audioFilesFound += 1
                    }
                }
            }

            if audioFilesFound > 0 {
                print("✅ Successfully processed \(audioFilesFound) audio files from folder: \(folderURL.lastPathComponent)")
            } else {
                print("⚠️ No audio files found in folder: \(folderURL.lastPathComponent)")
            }
        } catch {
            print("❌ Error reading folder contents for \(folderURL.lastPathComponent): \(error)")
        }
    }

    private func copyFileToSharedContainer(from sourceURL: URL) {
        // Instead of copying, store the URL and bookmark data for the main app to process
        storeSharedURL(sourceURL)
    }

    private func storeSharedURL(_ url: URL) {
        print("💾 Attempting to store shared URL: \(url.lastPathComponent)")

        // Reject network URLs
        if let scheme = url.scheme?.lowercased(), ["http", "https", "ftp", "sftp"].contains(scheme) {
            print("❌ Rejected network URL: \(url.absoluteString)")
            return
        }

        guard let sharedContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.daxmate.qqplayer.ios") else {
            print("❌ Failed to get shared container URL")
            return
        }

        print("📁 Shared container URL: \(sharedContainer.path)")

        let sharedDataURL = sharedContainer.appendingPathComponent("SharedAudioFiles.plist")
        print("💾 Shared data URL: \(sharedDataURL.path)")

        do {
            // Create bookmark data for security-scoped access
            let bookmarkData = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)

            // Load existing shared files or create new array
            var sharedFiles: [[String: Data]] = []
            if FileManager.default.fileExists(atPath: sharedDataURL.path) {
                print("📄 Existing plist found, loading...")
                if let data = try? Data(contentsOf: sharedDataURL),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [[String: Data]] {
                    sharedFiles = plist
                    print("📄 Loaded \(sharedFiles.count) existing entries")
                }
            } else {
                print("📄 No existing plist, creating new one")
            }

            // Add new file info
            let fileInfo: [String: Data] = [
                "url": url.absoluteString.data(using: .utf8) ?? Data(),
                "bookmark": bookmarkData,
                "filename": url.lastPathComponent.data(using: .utf8) ?? Data(),
            ]
            sharedFiles.append(fileInfo)
            print("➕ Added new file entry, total entries: \(sharedFiles.count)")

            // Save updated list
            let plistData = try PropertyListSerialization.data(fromPropertyList: sharedFiles, format: .xml, options: 0)
            try plistData.write(to: sharedDataURL)

            print("✅ Successfully stored shared audio file reference: \(url.lastPathComponent)")
        } catch {
            print("❌ Failed to store shared audio file reference: \(error)")
        }
    }

    private func completeRequest() {
        // Open main app to trigger library refresh
        openMainApp()

        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    private func openMainApp() {
        guard let url = URL(string: "tingfi://refresh") else {
            print("❌ Failed to create URL for main app")
            return
        }

        var responder: UIResponder? = self
        while responder != nil {
            if let application = responder as? UIApplication {
                application.open(url, options: [:], completionHandler: { success in
                    print(success ? "✅ Successfully opened main app" : "❌ Failed to open main app")
                })
                return
            }
            responder = responder?.next
        }

        // Fallback method for iOS 14+
        if let windowScene = view.window?.windowScene {
            windowScene.open(url, options: nil) { success in
                print(success ? "✅ Successfully opened main app via windowScene" : "❌ Failed to open main app via windowScene")
            }
        } else {
            print("❌ Could not find UIApplication or WindowScene to open main app")
        }
    }

}
