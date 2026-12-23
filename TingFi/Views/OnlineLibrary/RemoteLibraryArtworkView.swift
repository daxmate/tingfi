//
//  RemoteLibraryArtworkView.swift
//  TingFi
//
//  网络曲库浏览页（SMB / WebDAV）的封面缩略图薄封装（2026-12-23）。
//  两端统一调用点：macOS 直接复用 MacArtworkThumbnail / MacArtworkThumbnailFill；
//  iOS 走 ArtworkManager.getThumbnail（唯一封面入口）+ .tingfiArtworkRefreshed 刷新监听。
//  不另写封面缓存 / 提取。
//

import SwiftUI

/// 网络曲库音频行封面尺寸（iOS 对齐本地 TrackRowLabel 的 60pt）。
enum RemoteLibraryArtworkMetrics {
    #if os(iOS)
        static let listRowSize: CGFloat = 60
    #else
        static let listRowSize: CGFloat = 28
    #endif
}

struct RemoteLibraryArtworkView: View {
    let track: Track
    let size: CGFloat
    var cornerRadius: CGFloat = DesignTokens.radius4
    var placeholderIcon: String = "music.note"

    var body: some View {
        #if os(macOS)
            MacArtworkThumbnail(
                track: track,
                size: size,
                cornerRadius: cornerRadius,
                placeholderIcon: placeholderIcon
            )
        #else
            iOSRemoteArtworkImage(
                track: track,
                size: size,
                cornerRadius: cornerRadius,
                placeholderIcon: placeholderIcon
            )
        #endif
    }
}

/// 宽度自适应正方形封面（网格单元格用）。
struct RemoteLibraryArtworkFill: View {
    let track: Track
    var cornerRadius: CGFloat = DesignTokens.radius8
    var placeholderIcon: String = "music.note"

    var body: some View {
        #if os(macOS)
            MacArtworkThumbnailFill(
                track: track,
                cornerRadius: cornerRadius,
                placeholderIcon: placeholderIcon
            )
        #else
            GeometryReader { geo in
                iOSRemoteArtworkImage(
                    track: track,
                    size: geo.size.width,
                    cornerRadius: cornerRadius,
                    placeholderIcon: placeholderIcon
                )
            }
            .aspectRatio(1, contentMode: .fit)
        #endif
    }
}

#if os(iOS)
    /// iOS 缩略图实现（对齐 MacArtworkThumbnail 行为：异步加载 + 占位兜底 + 刷新通知重拉）。
    private struct iOSRemoteArtworkImage: View {
        @Environment(AppServices.self) private var injectedServices: AppServices?
        private var services: AppServices { injectedServices ?? AppServices.live }
        let track: Track
        let size: CGFloat
        let cornerRadius: CGFloat
        let placeholderIcon: String

        @State private var image: ArtworkImage?

        var body: some View {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.gray.opacity(0.18))
                .frame(width: size, height: size)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    } else {
                        Image(systemName: placeholderIcon)
                            .font(.system(size: max(size * 0.3, 10)))
                            .foregroundColor(.secondary)
                    }
                }
                .task(id: track.stableId) {
                    await loadImage()
                }
                .onReceive(NotificationCenter.default.publisher(for: .tingfiArtworkRefreshed)) { notification in
                    guard (notification.object as? String) == track.stableId else { return }
                    Task { await loadImage() }
                }
        }

        private func loadImage() async {
            image = await services.artworkManager.getThumbnail(for: track, maxPixelSize: max(size * 2, 80))
        }
    }
#endif
