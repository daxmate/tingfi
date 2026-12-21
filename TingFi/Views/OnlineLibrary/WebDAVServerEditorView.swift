//
//  WebDAVServerEditorView.swift
//  TingFi
//
//  网络曲库 T1 一期 · 服务器编辑（双端共用一个表单，2026-12-11）。
//
//  - 密码输入是 `SecureField`；编辑既有服务器时留空 = 保持原密码（不改 Keychain）。
//  - 保存前走唯一校验 `WebDAVSettingsValidator`；http:// 必须在页面上显式打开开关。
//  - 「测试连接」= PROPFIND 根目录（Depth:0），只报成功 / 失败，不改设置。
//

import SwiftUI

struct WebDAVServerEditorView: View {
    @Environment(\.dismiss) private var dismiss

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
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(WebDAVStrings.serverName, text: $displayName)
                        .macSettingsGlassField()
                    HStack(spacing: DesignTokens.space8) {
                        TextField("http://192.168.1.100:8081", text: $serverURL)
                            .webDAVNoAutocapitalization()
                            .macSettingsGlassField()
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
                    TextField(WebDAVStrings.username, text: $username)
                        .webDAVNoAutocapitalization()
                        .macSettingsGlassField()
                }
                #if os(iOS)
                .glassClearRowBackground()
                #endif

                Section {
                    SecureField(WebDAVStrings.password, text: $password)
                        .macSettingsGlassField()
                } footer: {
                    Text(WebDAVStrings.passwordHint)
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
            #endif
            #if os(iOS)
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
            #endif
            .navigationTitle(original == nil ? WebDAVStrings.addServer : WebDAVStrings.editServer)
            #if os(iOS)
                // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
                .toolbarBackground(.clear, for: .navigationBar)
                .toolbarBackground(.clear, for: .automatic)
            #endif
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

    private func candidate() -> WebDAVServer {
        WebDAVServer(
            id: original?.id ?? UUID(),
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username,
            allowInsecureHTTP: allowInsecureHTTP,
            trustSelfSignedCertificate: trustSelfSignedCertificate
        )
    }

    /// 规范化后的地址 scheme 为 https 时才显示「信任自签名证书」（http 时隐藏，状态仍保存在 candidate）。
    private var showsTrustSelfSignedCertificate: Bool {
        (try? WebDAVPath.normalizeBaseURL(serverURL))?.scheme?.lowercased() == "https"
    }

    private func save() {
        let server = candidate()
        switch WebDAVSettingsValidator.validate(server) {
        case .emptyDisplayName:
            validationKey = "webdav_error_empty_name"
        case .invalidURL:
            validationKey = "webdav_error_invalid_url"
        case .insecureHTTPNotAllowed:
            validationKey = "webdav_error_insecure_http"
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
