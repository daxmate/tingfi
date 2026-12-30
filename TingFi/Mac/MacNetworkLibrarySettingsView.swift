//
//  MacNetworkLibrarySettingsView.swift
//  TingFi
//
//  设置 → 网络曲库：WebDAV 与 SMB 合并到同一分类，页内用分段控件切换（2026-12-22）。
//  未来 AFP / NFS 在同一个容器里追加分支即可（本批不显示它们）。
//  TingFiMac target only。
//

import SwiftUI

struct MacNetworkLibrarySettingsView: View {
    @State private var kind: Kind = .webdav
    @State private var deleteSettings = DeleteSettings.load()

    /// 网络曲库类型（分段控件顺序 = 页面展示顺序；后续 AFP / NFS 在此追加）。
    enum Kind: String, CaseIterable, Identifiable {
        case webdav
        case smb

        var id: String { rawValue }

        var title: String {
            switch self {
            case .webdav: return "WebDAV"
            case .smb: return "SMB"
            }
        }
    }

    var body: some View {
        VStack(spacing: DesignTokens.space0) {
            // 服务器曲目入主曲库开关（默认关；Mac 与 iOS 共用 DeleteSettings 字段）。
            Form {
                Section {
                    Toggle("settings_include_server_tracks".localized, isOn: includeServerTracksBinding)
                } footer: {
                    Text("settings_include_server_tracks_footer".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .settingsAnchor(MacSettingsCatalog.networkLibraryIncludeServerTracks)
            }
            .formStyle(.grouped)
            .macSettingsGlassListBackground()
            .fixedSize(horizontal: false, vertical: true)

            Picker("", selection: $kind) {
                ForEach(Kind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, DesignTokens.space16)
            .padding(.vertical, DesignTokens.space12)

            switch kind {
            case .webdav:
                MacWebDAVSettingsView()
            case .smb:
                MacSMBSettingsView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
            deleteSettings = DeleteSettings.load()
        }
    }

    private var includeServerTracksBinding: Binding<Bool> {
        Binding(
            get: { deleteSettings.includeServerTracksInLibrary },
            set: { newValue in
                var settings = DeleteSettings.load()
                settings.includeServerTracksInLibrary = newValue
                settings.save()
                deleteSettings = settings
            }
        )
    }
}
