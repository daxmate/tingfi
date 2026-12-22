//
//  WebDAVServerEditorView.swift
//  TingFi
//
//  网络曲库 T1 一期 · 服务器编辑（双端共用一个表单，2026-12-11）。
//
//  - 密码输入是 `SecureField`；编辑既有服务器时留空 = 保持原密码（不改 Keychain）。
//  - 保存前走唯一校验 `WebDAVSettingsValidator`；http:// 必须在页面上显式打开开关。
//  - 「测试连接」= PROPFIND 根目录（Depth:0），只报成功 / 失败，不改设置。
//  - macOS 表单行统一走 MacFormRow（左标签 + 右控件，规范见 docs/mac-form-spec.md）；
//    地址示例只做 placeholder，不再充当 label。iOS 保持原生 Form / 导航栏语义。
//

import SwiftUI

struct WebDAVServerEditorView: View {
    @Environment(\.dismiss) private var dismiss

    /// 服务器地址示例：只做 placeholder（prompt），不作行标签。
    static let exampleServerURL = "http://192.168.1.100:8081"

    let original: WebDAVServer?
    /// 保存：候选服务器 + 新密码（空串 = 保持原密码 / 无密码）。
    let onSave: (WebDAVServer, String) -> Void
    /// 测试连接：服务器 + 当前输入的密码（空串时由调用方回退到已存凭据）。
    let onTest: (WebDAVServer, String) async throws -> Void

    @State private var displayName: String
    @State private var serverURL: String
    @State private var username: String
    @State private var password = ""
    @State private var allowInsecureHTTP: Bool
    @State private var trustSelfSignedCertificate: Bool
    @State private var libraryRootPath: String
    @State private var rootPath: String
    @State private var showingAddressHelp = false
    @State private var validationKey: String?
    @State private var isTesting = false
    @State private var testResultKey: String?

    init(
        original: WebDAVServer?,
        onSave: @escaping (WebDAVServer, String) -> Void,
        onTest: @escaping (WebDAVServer, String) async throws -> Void
    ) {
        self.original = original
        self.onSave = onSave
        self.onTest = onTest
        _displayName = State(initialValue: original?.displayName ?? "")
        _serverURL = State(initialValue: original?.serverURL ?? "")
        _username = State(initialValue: original?.username ?? "")
        _allowInsecureHTTP = State(initialValue: original?.allowInsecureHTTP ?? false)
        _trustSelfSignedCertificate = State(initialValue: original?.trustSelfSignedCertificate ?? false)
        _libraryRootPath = State(initialValue: original?.libraryRootPath ?? "")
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
                Text(original == nil ? WebDAVStrings.addServer : WebDAVStrings.editServer)
                    .font(.title2)
                    .fontWeight(.bold)
                Spacer()
                Button(WebDAVStrings.cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(WebDAVStrings.save) { save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
    #else
        // MARK: - iOS（保留 NavigationStack / navigationTitle / toolbar）

        private var iosBody: some View {
            NavigationStack {
                formContent
                    .navigationTitle(original == nil ? WebDAVStrings.addServer : WebDAVStrings.editServer)
                    // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
                    .toolbarBackground(.clear, for: .navigationBar)
                    .toolbarBackground(.clear, for: .automatic)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(WebDAVStrings.cancel) { dismiss() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(WebDAVStrings.save) { save() }
                        }
                    }
            }
        }
    #endif

    // MARK: - 表单内容（双端共用）

    private var formContent: some View {
        Form {
            Section {
                #if os(macOS)
                    MacFormRow(WebDAVStrings.serverName) {
                        TextField("", text: $displayName)
                            .macSettingsGlassField()
                    }
                    MacFormRow(WebDAVStrings.serverURL) {
                        HStack(spacing: DesignTokens.space8) {
                            TextField("", text: $serverURL, prompt: Text(Self.exampleServerURL))
                                .webDAVNoAutocapitalization()
                                .macSettingsGlassField()
                            addressHelpButton
                        }
                    }
                    MacFormRow(WebDAVStrings.username) {
                        TextField("", text: $username)
                            .webDAVNoAutocapitalization()
                            .macSettingsGlassField()
                    }
                #else
                    TextField(WebDAVStrings.serverName, text: $displayName)
                        .macSettingsGlassField()
                    HStack(spacing: DesignTokens.space8) {
                        TextField(WebDAVStrings.serverURL, text: $serverURL, prompt: Text(Self.exampleServerURL))
                            .webDAVNoAutocapitalization()
                            .macSettingsGlassField()
                        addressHelpButton
                    }
                    TextField(WebDAVStrings.username, text: $username)
                        .webDAVNoAutocapitalization()
                        .macSettingsGlassField()
                #endif
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif

            Section {
                #if os(macOS)
                    MacFormRow(WebDAVStrings.password) {
                        SecureField("", text: $password)
                            .macSettingsGlassField()
                    }
                #else
                    SecureField(WebDAVStrings.password, text: $password)
                        .macSettingsGlassField()
                #endif
            } footer: {
                Text(WebDAVStrings.passwordHint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif

            Section {
                #if os(macOS)
                    MacFormRow(WebDAVStrings.libraryRoot) {
                        TextField("", text: $libraryRootPath, prompt: Text("music"))
                            .webDAVNoAutocapitalization()
                            .macSettingsGlassField()
                    }
                #else
                    TextField(WebDAVStrings.libraryRoot, text: $libraryRootPath, prompt: Text("music"))
                        .webDAVNoAutocapitalization()
                        .macSettingsGlassField()
                #endif
            } footer: {
                Text(WebDAVStrings.libraryRootFooter)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif

            Section {
                #if os(macOS)
                    MacFormRow(WebDAVStrings.musicRoot) {
                        TextField("", text: $rootPath, prompt: Text("musics"))
                            .webDAVNoAutocapitalization()
                            .macSettingsGlassField()
                    }
                #else
                    TextField(WebDAVStrings.musicRoot, text: $rootPath, prompt: Text("musics"))
                        .webDAVNoAutocapitalization()
                        .macSettingsGlassField()
                #endif
            } footer: {
                Text(WebDAVStrings.musicRootFooter)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif

            Section {
                Toggle(WebDAVStrings.allowInsecureHTTP, isOn: $allowInsecureHTTP)
            } footer: {
                Text(WebDAVStrings.allowInsecureHTTPFooter)
                    .font(.caption)
                    .foregroundColor(allowInsecureHTTP ? .orange : .secondary)
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif

            if showsTrustSelfSignedCertificate {
                Section {
                    Toggle(WebDAVStrings.trustSelfSignedCertificate, isOn: $trustSelfSignedCertificate)
                } footer: {
                    Text(WebDAVStrings.trustSelfSignedCertificateFooter)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                #if os(iOS)
                .glassClearRowBackground()
                #endif
            }

            Section {
                Button {
                    runTest()
                } label: {
                    HStack(spacing: DesignTokens.space8) {
                        if isTesting {
                            ProgressView()
                        }
                        Text(isTesting ? WebDAVStrings.testing : WebDAVStrings.testConnection)
                    }
                }
                .disabled(isTesting)

                if let testResultKey {
                    Text(WebDAVStrings.message(for: testResultKey))
                        .font(.caption)
                        .foregroundColor(testResultKey == "webdav_test_success" ? .green : .red)
                }
                if let validationKey {
                    Text(WebDAVStrings.message(for: validationKey))
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
            #if os(iOS)
            .glassClearRowBackground()
            #endif
        }
        .macSheetGlassListBackground()
        #if os(macOS)
            .macGlassPopover(isPresented: $showingAddressHelp) {
                WebDAVAddressHelpView()
            }
        #else
            .macGlassSheet(isPresented: $showingAddressHelp) {
                WebDAVAddressHelpView()
            }
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
        #endif
    }

    private var addressHelpButton: some View {
        Button {
            showingAddressHelp = true
        } label: {
            Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(WebDAVStrings.addressHelpTitle)
        #if os(macOS)
            .help(WebDAVStrings.addressHelpTitle)
        #endif
    }

    private func candidate() -> WebDAVServer {
        WebDAVServer(
            id: original?.id ?? UUID(),
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username,
            allowInsecureHTTP: allowInsecureHTTP,
            trustSelfSignedCertificate: trustSelfSignedCertificate,
            libraryRootPath: WebDAVLibraryRoot.normalizedForStorage(libraryRootPath),
            rootPath: RemoteLibraryRootPath.normalizedForStorage(rootPath)
        )
    }

    /// 规范化后的地址 scheme 为 https 时才显示「信任自签名证书」（http 时隐藏，状态仍保存在 candidate）。
    private var showsTrustSelfSignedCertificate: Bool {
        (try? WebDAVPath.normalizeBaseURL(serverURL))?.scheme?.lowercased() == "https"
    }

    private func save() {
        if WebDAVLibraryRoot.normalize(libraryRootPath) == nil {
            validationKey = "webdav_error_invalid_library_root"
            return
        }
        if RemoteLibraryRootPath.normalize(rootPath) == nil {
            validationKey = "webdav_error_invalid_root_path"
            return
        }
        let server = candidate()
        switch WebDAVSettingsValidator.validate(server) {
        case .emptyDisplayName:
            validationKey = "webdav_error_empty_name"
        case .invalidURL:
            validationKey = "webdav_error_invalid_url"
        case .insecureHTTPNotAllowed:
            validationKey = "webdav_error_insecure_http"
        case .invalidLibraryRootPath:
            validationKey = "webdav_error_invalid_library_root"
        case .invalidRootPath:
            validationKey = "webdav_error_invalid_root_path"
        case nil:
            validationKey = nil
            onSave(server, password)
            dismiss()
        }
    }

    private func runTest() {
        let server = candidate()
        if let error = WebDAVSettingsValidator.validate(server) {
            validationKey = messageKey(for: error)
            return
        }
        validationKey = nil
        testResultKey = nil
        isTesting = true
        Task {
            do {
                try await onTest(server, password)
                testResultKey = "webdav_test_success"
            } catch {
                testResultKey = WebDAVErrorPresentation.messageKey(for: error)
            }
            isTesting = false
        }
    }

    private func messageKey(for error: WebDAVSettingsError) -> String {
        switch error {
        case .emptyDisplayName: return "webdav_error_empty_name"
        case .invalidURL: return "webdav_error_invalid_url"
        case .insecureHTTPNotAllowed: return "webdav_error_insecure_http"
        case .invalidLibraryRootPath: return "webdav_error_invalid_library_root"
        case .invalidRootPath: return "webdav_error_invalid_root_path"
        }
    }
}

private extension View {
    /// 地址 / 用户名字段关掉自动大写与纠错（iOS 独有 API，macOS 只关纠错）。
    @ViewBuilder
    func webDAVNoAutocapitalization() -> some View {
        #if os(iOS)
            self
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #else
            self.autocorrectionDisabled()
        #endif
    }
}
