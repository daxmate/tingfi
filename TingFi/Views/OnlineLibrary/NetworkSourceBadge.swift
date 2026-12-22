//
//  NetworkSourceBadge.swift
//  TingFi
//
//  网络曲目来源徽标（本地曲库页混入的网络行共用；2026-12-22 SMB-4）。
//  WebDAV = icloud + webdav_source_badge；SMB = connected drive + smb_source_badge。
//

import SwiftUI

struct NetworkSourceBadge: View {
    let track: Track

    var body: some View {
        if track.isWebDAV {
            badge(systemName: "icloud", label: WebDAVStrings.sourceBadge)
        } else if track.isSMB {
            badge(systemName: "externaldrive.connected.to.line.below", label: SMBStrings.sourceBadge)
        }
    }

    private func badge(systemName: String, label: String) -> some View {
        Image(systemName: systemName)
            .font(.caption2)
            .foregroundColor(.secondary)
            .accessibilityLabel(label)
    }
}
