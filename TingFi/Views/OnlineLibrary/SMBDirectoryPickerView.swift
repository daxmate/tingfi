//
//  SMBDirectoryPickerView.swift
//  TingFi
//
//  网络曲库 · 音乐目录选择 sheet（SMB，双端共用，2026-12-22）。
//
//  - 列出当前路径下的子目录（经注入闭包调用 SMBClient.listDirectory，视图不读 Keychain）。
//  - 点目录进入，可上一级；「选择此目录」回填相对共享根的路径；不用系统 NSOpenPanel。
//  - macOS 由调用方经 .macGlassSheet 呈现；iOS 用统一入口（等价 .sheet）。
//  - 文件夹图标用 App 强调色，间距/字号走 DesignTokens。
//

import SwiftUI

struct SMBDirectoryPickerView: View {
    let share: String
    let listDirectory: (String) async throws -> [SMBEntry]
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var appAccentColor
    @State private var pathStack: [String]
    @State private var directories: [SMBEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(
        share: String,
        initialPath: String,
        listDirectory: @escaping (String) async throws -> [SMBEntry],
        onSelect: @escaping (String) -> Void
    ) {
        self.share = share
        self.listDirectory = listDirectory
        self.onSelect = onSelect
        _pathStack = State(initialValue: RemoteLibraryRootPath.pathStack(initialPath))
    }

    private var currentPath: String { pathStack.last ?? "" }

    private var displayPath: String {
        SMBIdentity.directoryRemotePath(share: share, directory: currentPath)
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            header
            Divider()
            pathBar
            Divider()
            content
        }
        .frame(minWidth: 380, minHeight: 340)
        .task(id: currentPath) { await reload() }
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space12) {
            Text(SMBStrings.directoryPickerTitle)
                .font(.headline)
            Spacer()
            Button(SMBStrings.cancel) { dismiss() }
            Button(SMBStrings.chooseDirectory) {
                onSelect(currentPath)
                dismiss()
            }
            #if os(macOS)
            .keyboardShortcut(.defaultAction)
            #endif
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space12)
    }

    private var pathBar: some View {
        HStack(spacing: DesignTokens.space8) {
            Button {
                guard !pathStack.isEmpty else { return }
                pathStack.removeLast()
            } label: {
                Label(SMBStrings.up, systemImage: "chevron.up")
            }
            .buttonStyle(.plain)
            .disabled(pathStack.isEmpty)

            Text(displayPath)
                .font(.callout)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space8)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading, directories.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            Text(errorMessage)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(DesignTokens.space16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if directories.isEmpty {
            Text(SMBStrings.emptyFolder)
                .font(.callout)
                .foregroundColor(.secondary)
                .padding(DesignTokens.space16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            directoryList
        }
    }

    private var directoryList: some View {
        List(directories) { entry in
            Button {
                pathStack.append(SMBIdentity.smbPath(directory: currentPath, name: entry.name))
            } label: {
                HStack(spacing: DesignTokens.space12) {
                    Image(systemName: "folder.fill")
                        .foregroundColor(appAccentColor)
                        .font(.system(size: DesignTokens.font20))
                        .frame(width: DesignTokens.space24)
                    Text(entry.name)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        #else
        .listStyle(.inset)
        #endif
        .macSheetGlassListBackground()
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let listed = try await listDirectory(currentPath)
            guard !Task.isCancelled else { return }
            directories = listed.filter(\.isDirectory)
        } catch is CancellationError {
            return
        } catch let smbError as SMBError where smbError == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = SMBStrings.errorMessage(for: error)
        }
    }
}
