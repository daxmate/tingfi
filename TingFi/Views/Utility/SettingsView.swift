//
//  SettingsView.swift
//  TingFi
//
//  iOS 设置首页（齿轮 → sheet）。
//  2026-11-12 设置页分类化（用户拍板 A 方案）：原「一个 Form 平铺约 10 个 Section」
//  改为分类入口列表，每类进独立子页（两下即达）；外层 NavigationView / sheet 形态、
//  齿轮入口（LibraryView）、Done 按钮与底部安全区留白均不变。
//  各分类页内容见 Views/Utility/Settings/。
//

import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var deleteSettings = DeleteSettings.load()

    var body: some View {
        NavigationView {
            List {
                Section {
                    NavigationLink(destination: SettingsAppearanceView()) {
                        SettingsCategoryRow(
                            title: Localized.appearance,
                            systemImage: "paintbrush.fill",
                            tint: .blue
                        )
                    }

                    NavigationLink(destination: SettingsAudioView()) {
                        SettingsCategoryRow(
                            title: Localized.audioSettings,
                            systemImage: "waveform",
                            tint: .purple
                        )
                    }

                    NavigationLink(destination: SettingsLyricsView()) {
                        SettingsCategoryRow(
                            title: Localized.lyricsDisplay,
                            systemImage: "text.quote",
                            tint: .indigo
                        )
                    }

                    NavigationLink(destination: SettingsLibraryView()) {
                        SettingsCategoryRow(
                            title: Localized.librarySection,
                            systemImage: "books.vertical.fill",
                            tint: .orange
                        )
                    }

                    #if os(iOS)
                        NavigationLink(destination: SettingsLastFMView()) {
                            SettingsCategoryRow(
                                title: "lastfm_settings_title".localized,
                                systemImage: "music.note.list",
                                tint: .red
                            )
                        }
                    #endif
                }
                .glassClearRowBackground()

                // S2 M1-UI：局域网同步设置（Client 侧：主机列表/扫码/手输配对）
                // 2026-11-12 复核补回：原 Section 的 header / footer 文案（sync_settings /
                // sync_settings_footer）是页面说明信息，拆分类时不能丢。
                Section {
                    NavigationLink(destination: SyncSettingsView()) {
                        SettingsCategoryRow(
                            title: "sync_settings".localized,
                            systemImage: "arrow.triangle.2.circlepath",
                            tint: .green
                        )
                    }
                    // T14（2026-12-11）iPhone 遥控 Mac 播放（已配对设备 + 加密会话）。
                    NavigationLink(destination: RemotePlaybackView()) {
                        SettingsCategoryRow(
                            title: "remote_playback_title".localized,
                            systemImage: "iphone.radiowaves.left.and.right",
                            tint: .blue
                        )
                    }
                } header: {
                    Text("sync_settings".localized)
                } footer: {
                    Text("sync_settings_footer".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .glassClearRowBackground()

                // 服务器曲目入主曲库开关（默认关；与 macOS 共用 DeleteSettings 字段）
                Section {
                    Toggle("settings_include_server_tracks".localized, isOn: includeServerTracksBinding)
                } header: {
                    Text("settings_category_network_library".localized)
                } footer: {
                    Text("settings_include_server_tracks_footer".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .glassClearRowBackground()

                // T1 网络曲库（WebDAV 只读浏览 + 下载缓存；2026-12-11）
                // SMB-1（2026-12-22）：SMB 共享设置入口
                Section {
                    NavigationLink(destination: WebDAVSettingsView()) {
                        SettingsCategoryRow(
                            title: WebDAVStrings.title,
                            systemImage: "externaldrive.connected.to.line.below",
                            tint: .cyan
                        )
                    }
                    NavigationLink(destination: SMBSettingsView()) {
                        SettingsCategoryRow(
                            title: SMBStrings.title,
                            systemImage: "network",
                            tint: .teal
                        )
                    }
                } footer: {
                    Text(WebDAVStrings.settingsFooter)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .glassClearRowBackground()

                // B11 本地通知：四类事件开关（默认全关，进子页再开）
                Section {
                    NavigationLink(destination: SettingsNotificationsView()) {
                        SettingsCategoryRow(
                            title: Localized.notifCategory,
                            systemImage: "bell.badge.fill",
                            tint: .red
                        )
                    }
                }
                .glassClearRowBackground()

                Section {
                    NavigationLink(destination: FeatureGuideView()) {
                        SettingsCategoryRow(
                            title: Localized.featureGuide,
                            systemImage: "hand.point.up.left.fill",
                            tint: .teal
                        )
                    }

                    NavigationLink(destination: SettingsAboutView()) {
                        SettingsCategoryRow(
                            title: Localized.information,
                            systemImage: "info.circle.fill",
                            tint: .gray
                        )
                    }
                }
                .glassClearRowBackground()
            }
            .listStyle(.insetGrouped)
            .onReceive(NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)) { _ in
                deleteSettings = DeleteSettings.load()
            }
            // 封面毛玻璃底（分组底在玻璃生效时隐藏、未生效回落 .automatic，见 ArtworkGlassGroupedListModifier）
            .artworkGlassGroupedList {
                ScreenSpecificBackgroundView(screen: .library)
            }
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 100)
            }
            .navigationTitle(Localized.settings)
            .navigationBarTitleDisplayMode(.inline)
            // 真透明导航栏（与库页面同款：背景让路给封面玻璃）
            .toolbarBackground(.clear, for: .navigationBar)
            .toolbarBackground(.clear, for: .automatic)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(Localized.done) {
                        dismiss()
                    }
                }
            }
        }
    }
}

private extension SettingsView {
    var includeServerTracksBinding: Binding<Bool> {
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

#Preview {
    SettingsView()
}
