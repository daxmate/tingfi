//
//  WebDAVSettingsView.swift
//  TingFi
//
//  网络曲库 T1 一期 · iOS 设置页（设置 → 网络曲库，2026-12-11）。
//
//  - 服务器：新增 / 编辑 / 删除（左滑），点条目进远程浏览。
//  - 缓存：上限 1/2/5/10GB、离线保留开关、当前用量与清理。
//  - 密码只写 Keychain；设置文档（UserDefaults）里没有密码字段。
//
// target: ios-only
//

import SwiftUI

struct WebDAVSettingsView: View {
    @State private var settings = WebDAVSettingsStore().load()
    @State private var isAddingServer = false
    @State private var editingServer: WebDAVServer?
    @State private var pendingDelete: WebDAVServer?
    @State private var showDeleteConfirm = false
    @State private var cacheBytes: Int64 = 0
    @State private var showClearConfirm = false
    @State private var clearMessageKey: String?

    private let store = WebDAVSettingsStore()
    private let credentials = WebDAVCredentialStore()
    private let cache = WebDAVCacheStore(rootURL: WebDAVCacheStore.defaultRootURL())

    var body: some View {
        Form {
            Section {
                if settings.servers.isEmpty {
                    Text(WebDAVStrings.serversEmpty)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                ForEach(settings.servers) { server in
                    NavigationLink {
                        WebDAVLibraryView(server: server, settings: settings, cache: cache)
                    } label: {
                        VStack(alignment: .leading, spacing: DesignTokens.space2) {
                            Text(server.displayName)
                            Text(server.serverURL)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = server
                            showDeleteConfirm = true
                        } label: {
                            Text(WebDAVStrings.delete)
                        }
                        Button {
                            editingServer = server
                        } label: {
                            Text(WebDAVStrings.edit)
                        }
                        .tint(.blue)
                    }
                }
                Button {
                    isAddingServer = true
                } label: {
                    Label(WebDAVStrings.addServer, systemImage: "plus.circle.fill")
                }
            } header: {
                Text(WebDAVStrings.serversSection)
            } footer: {
                Text(WebDAVStrings.settingsFooter)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .glassClearRowBackground()

            Section {
                Picker(WebDAVStrings.cacheLimit, selection: cacheLimitBinding) {
                    ForEach(WebDAVCacheLimit.allCases) { limit in
                        Text(ByteCountFormatter.string(fromByteCount: limit.bytes, countStyle: .file))
                            .tag(limit)
                    }
                }
                Toggle(WebDAVStrings.offlineRetain, isOn: offlineRetainBinding)
                HStack {
                    Text(WebDAVStrings.cacheUsage)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                        .foregroundColor(.secondary)
                }
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Text(WebDAVStrings.clearCache)
                }
                if let clearMessageKey {
                    Text(WebDAVStrings.message(for: clearMessageKey))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text(WebDAVStrings.cacheSection)
            } footer: {
                Text(WebDAVStrings.offlineRetainFooter)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .glassClearRowBackground()
        }
        // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        .navigationTitle(WebDAVStrings.title)
        .navigationBarTitleDisplayMode(.inline)
        // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
        .toolbarBackground(.clear, for: .navigationBar)
        .toolbarBackground(.clear, for: .automatic)
        .task {
            _ = try? await cache.evictIfNeeded(limit: settings.cacheLimitBytes)
            cacheBytes = await cache.totalSize()
        }
        .sheet(isPresented: $isAddingServer) {
            editor(original: nil)
        }
        .sheet(item: $editingServer) { server in
            editor(original: server)
        }
        .alert(
            WebDAVStrings.deleteServerConfirm,
            isPresented: $showDeleteConfirm,
            presenting: pendingDelete
        ) { server in
            Button(WebDAVStrings.delete, role: .destructive) { delete(server) }
            Button(WebDAVStrings.cancel, role: .cancel) {}
        } message: { server in
            Text(server.displayName)
        }
        .confirmationDialog(
            WebDAVStrings.clearCacheConfirm,
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(WebDAVStrings.clearCache, role: .destructive) { clearCache() }
            Button(WebDAVStrings.cancel, role: .cancel) {}
        }
    }

    private var cacheLimitBinding: Binding<WebDAVCacheLimit> {
        Binding(
            get: { WebDAVCacheLimit.nearest(to: settings.cacheLimitBytes) },
            set: { limit in
                settings.cacheLimitBytes = limit.bytes
                try? store.save(settings)
            }
        )
    }

    private var offlineRetainBinding: Binding<Bool> {
        Binding(
            get: { settings.offlineRetain },
            set: { value in
                settings.offlineRetain = value
                try? store.save(settings)
            }
        )
    }

    // MARK: - 编辑

    private func editor(original: WebDAVServer?) -> some View {
        WebDAVServerEditorView(
            original: original,
            onSave: { server, password in
                persist(server, password: password)
            },
            onTest: { server, password in
                let secret: String
                if password.isEmpty {
                    let stored = (try? credentials.loadPassword(for: server.id)) ?? nil
                    secret = stored ?? ""
                } else {
                    secret = password
                }
                let config = try WebDAVSettingsValidator.makeConfig(server)
                let client = try WebDAVClient(config: config, password: secret)
                try await client.probe()
            }
        )
    }

    private func persist(_ server: WebDAVServer, password: String) {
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
        if !password.isEmpty {
            try? credentials.savePassword(password, for: server.id)
        }
        if let original,
           WebDAVLibraryRoot.normalizedForStorage(original.libraryRootPath)
           != WebDAVLibraryRoot.normalizedForStorage(server.libraryRootPath) {
            NetworkLibraryOrphanCleanup.webDAVLibraryRootChanged(server: server)
        }
    }

    private func delete(_ server: WebDAVServer) {
        var document = settings
        document.servers.removeAll { $0.id == server.id }
        do {
            try store.save(document)
            settings = document
        } catch {
            return
        }
        try? credentials.deletePassword(for: server.id)
        NetworkLibraryOrphanCleanup.webDAVServerDeleted(serverID: server.id.uuidString)
    }

    private func clearCache() {
        Task {
            let keepOffline = settings.offlineRetain
            _ = try? await cache.clear(keepOffline: keepOffline)
            cacheBytes = await cache.totalSize()
            clearMessageKey = "webdav_cache_cleared"
        }
    }
}
