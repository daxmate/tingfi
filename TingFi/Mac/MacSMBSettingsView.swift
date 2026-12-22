//
//  MacSMBSettingsView.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-1 · macOS 设置页（设置 → SMB 共享，2026-12-22）。
//
//  与 iOS 页共用 SMBServerEditorView / SMBSettings / SMBCredentialStore；
//  本文件只做 macOS 的列表形态（行内编辑 / 删除）与窗口玻璃。
//  SMB-1 不做浏览 / 播放 / 下载缓存（SMB-2 再接）。
//
//  target: macos-only
//

import SwiftUI

struct MacSMBSettingsView: View {
    @State private var settings = SMBSettingsStore().load()
    @State private var isAddingServer = false
    @State private var editingServer: SMBServer?
    @State private var pendingDelete: SMBServer?
    @State private var showDeleteConfirm = false

    private let store = SMBSettingsStore()
    private let credentials = SMBCredentialStore()

    var body: some View {
        Form {
            Section {
                if settings.servers.isEmpty {
                    Text(SMBStrings.serversEmpty)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                ForEach(settings.servers) { server in
                    HStack(spacing: DesignTokens.space12) {
                        VStack(alignment: .leading, spacing: DesignTokens.space2) {
                            Text(server.displayName)
                            Text(server.addressSummary)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(SMBStrings.edit) { editingServer = server }
                        Button(role: .destructive) {
                            pendingDelete = server
                            showDeleteConfirm = true
                        } label: {
                            Text(SMBStrings.delete)
                        }
                    }
                }
                Button {
                    isAddingServer = true
                } label: {
                    Label(SMBStrings.addServer, systemImage: "plus.circle.fill")
                }
            } header: {
                Text(SMBStrings.serversSection)
            } footer: {
                Text(SMBStrings.settingsFooter)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .macGlassSheet(isPresented: $isAddingServer) {
            editor(original: nil)
        }
        .macGlassSheet(item: $editingServer) { server in
            editor(original: server)
        }
        .alert(
            SMBStrings.deleteServerConfirm,
            isPresented: $showDeleteConfirm,
            presenting: pendingDelete
        ) { server in
            Button(SMBStrings.delete, role: .destructive) { delete(server) }
            Button(SMBStrings.cancel, role: .cancel) {}
        } message: { server in
            Text(server.displayName)
        }
    }

    private func editor(original: SMBServer?) -> some View {
        SMBServerEditorView(
            original: original,
            onSave: { server, password in
                persist(server, password: password)
            },
            onListShares: { server, password in
                try await listShares(server: server, password: password)
            },
            onListDirectory: { server, password, path in
                try await listDirectory(server: server, password: password, path: path)
            }
        )
    }

    private func listShares(server: SMBServer, password: String) async throws -> [SMBShare] {
        let secret = credentials.resolvedPassword(input: password, for: server)
        let configuration = try server.makeConnectionConfiguration()
        let client = SMBClient(configuration: configuration, password: secret)
        return try await client.listShares()
    }

    private func listDirectory(server: SMBServer, password: String, path: String) async throws -> [SMBEntry] {
        let secret = credentials.resolvedPassword(input: password, for: server)
        let configuration = try server.makeConnectionConfiguration()
        let client = SMBClient(configuration: configuration, password: secret)
        return try await client.listDirectory(path: path)
    }

    private func persist(_ server: SMBServer, password: String) {
        var document = settings
        let original = document.servers.first(where: { $0.id == server.id })
        if let index = document.servers.firstIndex(where: { $0.id == server.id }) {
            document.servers[index] = server
        } else {
            document.servers.append(server)
        }
        do {
            try store.save(document)
            settings = document
        } catch {
            return
        }
        if server.isGuest {
            try? credentials.deletePassword(for: server.id)
        } else if !password.isEmpty {
            try? credentials.savePassword(password, for: server.id)
        }
        if let original,
           SMBLibraryPlan.normalizedRootPath(original.rootPath)
           != SMBLibraryPlan.normalizedRootPath(server.rootPath)
           || original.share != server.share {
            NetworkLibraryOrphanCleanup.smbLibraryRootChanged(server: server)
        }
    }

    private func delete(_ server: SMBServer) {
        var document = settings
        document.servers.removeAll { $0.id == server.id }
        do {
            try store.save(document)
            settings = document
        } catch {
            return
        }
        try? credentials.deletePassword(for: server.id)
        NetworkLibraryOrphanCleanup.smbServerDeleted(serverID: server.id.uuidString)
    }
}
