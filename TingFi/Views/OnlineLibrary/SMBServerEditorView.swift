//
//  SMBServerEditorView.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-1 · 服务器编辑（双端共用一个表单，2026-12-22）。
//
//  - 拆分表单：显示名 / 主机 / 端口（默认 445）/ 共享名 / 用户名 / 密码 / 域名（可选）/
//    访客开关（勾选后禁用用户名·密码·域名）/ 启用 SMB3 加密开关（默认开）。
//  - 粘贴或输入 smb://... 一键解析填充（复用 SMBAddress.parse）；URL 里的密码只进
//    本表单的 SecureField 状态，保存时由调用方写入 Keychain，绝不进 SMBServer / UserDefaults。
//  - 「列出共享」走注入的 onListShares（SMBClient.listShares）：加载中 / 错误文案；
//    点共享名即填入「共享名」。
//  - 「音乐目录（可选）」= 侧栏点开直达的相对共享根路径；可用内置目录选择 sheet
//    （onListDirectory 注入）选择，也可手输。
//  - 保存前走唯一校验 SMBSettingsValidator；编辑既有服务器时密码留空 = 保持原密码。
//  - macOS 表单行统一走 MacFormRow（规范见 docs/mac-form-spec.md）；iOS 保持原生 Form。
//

import SwiftUI

struct SMBServerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccentColor) private var appAccentColor

    /// 地址示例只做 placeholder（prompt），不作行标签。
    static let exampleAddress = "smb://alice@192.168.1.10/Music"

    let original: SMBServer?
    /// 保存：候选服务器 + 新密码（空串 = 保持原密码 / 无密码；guest 恒空串）。
    let onSave: (SMBServer, String) -> Void
    /// 列出共享：服务器 + 当前输入密码（空串时由调用方回退到已存凭据）。
    let onListShares: (SMBServer, String) async throws -> [SMBShare]
    /// 列出目录：服务器 + 当前输入密码（空串时由调用方回退到已存凭据）+ 相对共享根的路径。
    let onListDirectory: (SMBServer, String, String) async throws -> [SMBEntry]

    @State private var addressInput = ""
    @State private var displayName: String
    @State private var host: String
    @State private var portText: String
    @State private var share: String
    @State private var username: String
    @State private var password = ""
    @State private var domain: String
    @State private var isGuest: Bool
    @State private var requiresEncryption: Bool
    @State private var rootPath: String
    @State private var pickerServer: SMBServer?
    @State private var message: String?
    @State private var shareList: [SMBShare] = []
    @State private var listMessage: String?
    @State private var isListing = false

    init(
        original: SMBServer?,
        onSave: @escaping (SMBServer, String) -> Void,
        onListShares: @escaping (SMBServer, String) async throws -> [SMBShare],
        onListDirectory: @escaping (SMBServer, String, String) async throws -> [SMBEntry]
    ) {
        self.original = original
        self.onSave = onSave
        self.onListShares = onListShares
        self.onListDirectory = onListDirectory
        _displayName = State(initialValue: original?.displayName ?? "")
        _host = State(initialValue: original?.host ?? "")
        _portText = State(initialValue: String(original?.port ?? SMBAddress.defaultPort))
        _share = State(initialValue: original?.share ?? "")
        _username = State(initialValue: original?.username ?? "")
        _domain = State(initialValue: original?.domain ?? "")
        _isGuest = State(initialValue: original?.isGuest ?? false)
        _requiresEncryption = State(initialValue: original?.requiresEncryption ?? true)
        _rootPath = State(initialValue: original?.rootPath ?? "")
    }

    var body: some View {
        #if os(macOS)
            macBody
        #else
            iosBody
        #endif
    }

    // MARK: - macOS（自制 header，无 NavigationStack 白条）

    #if os(macOS)
        private var macBody: some View {
            VStack(spacing: DesignTokens.space0) {
                macHeader
                formContent
                    .formStyle(.grouped)
            }
        }

        private var macHeader: some View {
            HStack(spacing: DesignTokens.space12) {
                Text(original == nil ? SMBStrings.addServer : SMBStrings.editServer)
                    .font(.title2)
                    .fontWeight(.bold)
                Spacer()
                Button(SMBStrings.cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(SMBStrings.save) { save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
    #else
        // MARK: - iOS（保留 NavigationStack / navigationTitle / toolbar）

        private var iosBody: some View {
            NavigationStack {
                formContent
                    .navigationTitle(original == nil ? SMBStrings.addServer : SMBStrings.editServer)
                    .toolbarBackground(.clear, for: .navigationBar)
                    .toolbarBackground(.clear, for: .automatic)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(SMBStrings.cancel) { dismiss() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(SMBStrings.save) { save() }
                        }
                    }
            }
        }
    #endif

    // MARK: - 表单内容（双端共用）

    private var formContent: some View {
        Form {
            addressSection
            if let message {
                Section {
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.red)
                }
                #if os(iOS)
                .glassClearRowBackground()
                #endif
            }
            serverSection
            musicDirectorySection
            accountSection
            encryptionSection

            Section {
                Button {
                    listShares()
                } label: {
                    HStack(spacing: DesignTokens.space8) {
                        if isListing {
                            ProgressView()
                        }
                        Text(isListing ? SMBStrings.listingShares : SMBStrings.listShares)
                    }
                }
                .disabled(isListing)

                if let listMessage {
                    Text(listMessage)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            } header: {
                Text(SMBStrings.sharesSection)
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif
        }
        .macSheetGlassListBackground()
        .macGlassSheet(item: $pickerServer) { server in
            SMBDirectoryPickerView(
                share: server.share,
                initialPath: rootPath,
                listDirectory: { path in
                    try await onListDirectory(server, isGuest ? "" : password, path)
                },
                onSelect: { path in
                    rootPath = path
                }
            )
        }
        #if os(iOS)
        .artworkGlassGroupedList {
            ScreenSpecificBackgroundView(screen: .library)
        }
        #endif
    }

    // MARK: - 地址解析

    private var addressSection: some View {
        Section {
            #if os(macOS)
                MacFormRow(SMBStrings.addressInput) {
                    HStack(spacing: DesignTokens.space8) {
                        TextField("", text: $addressInput, prompt: Text(Self.exampleAddress))
                            .smbNoAutocapitalization()
                            .macSettingsGlassField()
                        Button(SMBStrings.addressParse) { parseAddress() }
                    }
                }
            #else
                TextField(SMBStrings.addressInput, text: $addressInput, prompt: Text(Self.exampleAddress))
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
                Button(SMBStrings.addressParse) { parseAddress() }
            #endif
        } header: {
            Text(SMBStrings.addressSection)
        } footer: {
            Text(SMBStrings.addressHint)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        #if os(iOS)
        .glassClearRowBackground()
        #endif
    }

    // MARK: - 服务器

    private var serverSection: some View {
        Section {
            #if os(macOS)
                MacFormRow(SMBStrings.displayName) {
                    TextField("", text: $displayName)
                        .macSettingsGlassField()
                }
                MacFormRow(SMBStrings.host) {
                    TextField("", text: $host, prompt: Text("192.168.1.10"))
                        .smbNoAutocapitalization()
                        .macSettingsGlassField()
                }
                MacFormRow(SMBStrings.port) {
                    TextField("", text: $portText, prompt: Text("445"))
                        .smbNoAutocapitalization()
                        .macSettingsGlassField()
                }
                MacFormRow(SMBStrings.share) {
                    TextField("", text: $share, prompt: Text("music"))
                        .smbNoAutocapitalization()
                        .macSettingsGlassField()
                }
            #else
                TextField(SMBStrings.displayName, text: $displayName)
                    .macSettingsGlassField()
                TextField(SMBStrings.host, text: $host, prompt: Text("192.168.1.10"))
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
                TextField(SMBStrings.port, text: $portText, prompt: Text("445"))
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
                TextField(SMBStrings.share, text: $share, prompt: Text("music"))
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
            #endif

            if !shareList.isEmpty {
                ForEach(shareList) { candidate in
                    Button {
                        share = candidate.name
                    } label: {
                        HStack(spacing: DesignTokens.space8) {
                            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                                Text(candidate.name)
                                    .foregroundColor(.primary)
                                if let comment = candidate.comment {
                                    Text(comment)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            if candidate.name == share.trimmingCharacters(in: .whitespacesAndNewlines) {
                                Image(systemName: "checkmark")
                                    .foregroundColor(appAccentColor)
                            }
                        }
                    }
                }
            }
        } header: {
            Text(SMBStrings.serversSection)
        }
        #if os(iOS)
        .glassClearRowBackground()
        #endif
    }

    // MARK: - 账户

    private var accountSection: some View {
        Section {
            #if os(macOS)
                MacFormRow(SMBStrings.username) {
                    TextField("", text: $username)
                        .smbNoAutocapitalization()
                        .macSettingsGlassField()
                }
                .disabled(isGuest)
                MacFormRow(SMBStrings.password) {
                    SecureField("", text: $password, prompt: Text(passwordPlaceholder))
                        .macSettingsGlassField()
                }
                .disabled(isGuest)
                MacFormRow(SMBStrings.domain) {
                    TextField("", text: $domain, prompt: Text("WORKGROUP"))
                        .smbNoAutocapitalization()
                        .macSettingsGlassField()
                }
                .disabled(isGuest)
                Toggle(SMBStrings.guest, isOn: $isGuest)
            #else
                TextField(SMBStrings.username, text: $username)
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
                    .disabled(isGuest)
                SecureField(SMBStrings.password, text: $password, prompt: Text(passwordPlaceholder))
                    .macSettingsGlassField()
                    .disabled(isGuest)
                TextField(SMBStrings.domain, text: $domain, prompt: Text("WORKGROUP"))
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
                    .disabled(isGuest)
                Toggle(SMBStrings.guest, isOn: $isGuest)
            #endif
        } footer: {
            VStack(alignment: .leading, spacing: DesignTokens.space4) {
                Text(SMBStrings.passwordHint)
                Text(SMBStrings.guestFooter)
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        #if os(iOS)
        .glassClearRowBackground()
        #endif
    }

    // MARK: - 音乐目录

    private var musicDirectorySection: some View {
        Section {
            #if os(macOS)
                MacFormRow(SMBStrings.musicDirectory) {
                    HStack(spacing: DesignTokens.space8) {
                        TextField("", text: $rootPath, prompt: Text("musics"))
                            .smbNoAutocapitalization()
                            .macSettingsGlassField()
                        Button(SMBStrings.chooseDirectory) { openDirectoryPicker() }
                    }
                }
            #else
                TextField(SMBStrings.musicDirectory, text: $rootPath, prompt: Text("musics"))
                    .smbNoAutocapitalization()
                    .macSettingsGlassField()
                Button(SMBStrings.chooseDirectory) { openDirectoryPicker() }
            #endif
        } footer: {
            Text(SMBStrings.musicDirectoryFooter)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        #if os(iOS)
        .glassClearRowBackground()
        #endif
    }

    // MARK: - 加密

    private var encryptionSection: some View {
        Section {
            Toggle(SMBStrings.requiresEncryption, isOn: $requiresEncryption)
        } footer: {
            Text(SMBStrings.requiresEncryptionFooter)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        #if os(iOS)
        .glassClearRowBackground()
        #endif
    }

    // MARK: - 逻辑

    private var passwordPlaceholder: String {
        original == nil ? "" : SMBStrings.passwordKeepPlaceholder
    }

    /// 候选服务器（port 解析失败 → nil 并给出错误文案）。
    private func makeCandidate() -> SMBServer? {
        let trimmedPort = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmedPort), (1 ... 65535).contains(port) else {
            message = SMBStrings.validationMessage(for: .invalidPort)
            return nil
        }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHost = (try? SMBAddress.normalizeHost(trimmedHost)) ?? trimmedHost
        return SMBServer(
            id: original?.id ?? UUID(),
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            host: normalizedHost,
            port: port,
            share: share.trimmingCharacters(in: .whitespacesAndNewlines),
            username: isGuest ? "" : username.trimmingCharacters(in: .whitespacesAndNewlines),
            domain: isGuest ? "" : domain.trimmingCharacters(in: .whitespacesAndNewlines),
            isGuest: isGuest,
            requiresEncryption: requiresEncryption,
            rootPath: RemoteLibraryRootPath.normalizedForStorage(rootPath)
        )
    }

    private func openDirectoryPicker() {
        guard let server = makeCandidate() else { return }
        if let error = SMBSettingsValidator.validateConnection(server) {
            message = SMBStrings.validationMessage(for: error)
            return
        }
        let trimmedShare = server.share.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedShare.isEmpty {
            message = SMBStrings.validationMessage(for: .emptyShare)
            return
        }
        if !SMBShareName.isValid(trimmedShare) {
            message = SMBStrings.validationMessage(for: .invalidShare)
            return
        }
        message = nil
        pickerServer = server
    }

    private func parseAddress() {
        let raw = addressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            message = SMBStrings.validationMessage(for: .emptyHost)
            return
        }
        do {
            let address = try SMBAddress.parse(raw)
            host = address.host
            portText = String(address.port)
            if let parsedShare = address.share {
                share = parsedShare
            }
            if let parsedUsername = address.username {
                username = parsedUsername
            }
            if let parsedDomain = address.domain {
                domain = parsedDomain
            }
            if let parsedPassword = address.password {
                password = parsedPassword
            }
            if address.username != nil || address.password != nil {
                isGuest = false
            }
            if displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                displayName = address.host
            }
            addressInput = ""
            message = nil
        } catch {
            message = SMBStrings.errorMessage(for: error)
        }
    }

    private func listShares() {
        guard let server = makeCandidate() else { return }
        if let error = SMBSettingsValidator.validateConnection(server) {
            message = SMBStrings.validationMessage(for: error)
            return
        }
        message = nil
        listMessage = nil
        shareList = []
        isListing = true
        let inputPassword = isGuest ? "" : password
        Task {
            do {
                let shares = try await onListShares(server, inputPassword)
                shareList = shares
                if shares.isEmpty {
                    listMessage = SMBStrings.sharesEmpty
                }
            } catch {
                listMessage = SMBStrings.errorMessage(for: error)
            }
            isListing = false
        }
    }

    private func save() {
        if RemoteLibraryRootPath.normalize(rootPath) == nil {
            message = SMBStrings.validationMessage(for: .invalidRootPath)
            return
        }
        guard let server = makeCandidate() else { return }
        if let error = SMBSettingsValidator.validate(server) {
            message = SMBStrings.validationMessage(for: error)
            return
        }
        message = nil
        onSave(server, isGuest ? "" : password)
        dismiss()
    }
}

private extension View {
    /// 地址 / 主机 / 共享名 / 用户名字段关掉自动大写与纠错（iOS 独有 API，macOS 只关纠错）。
    @ViewBuilder
    func smbNoAutocapitalization() -> some View {
        #if os(iOS)
            self
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #else
            self.autocorrectionDisabled()
        #endif
    }
}
