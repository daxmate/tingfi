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
    }
}
