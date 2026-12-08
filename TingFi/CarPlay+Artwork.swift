//
//  CarPlay+Artwork.swift
//  TingFi
// target: ios-only（CarPlay 只在 iOS target；Mac 不编）
//
//  CarPlay 列表封面：尺寸裁剪、拼贴、占位图、自定义封面读取。
//  从 CarPlaySceneDelegate.swift 拆出（F06 增加内容刷新逻辑后触到 600 行预算）。
//

import CarPlay
import Foundation
import UIKit

// Helper function to resize images for CarPlay with aspect-fill cropping
@MainActor
func resizeImageForCarPlay(_ image: UIImage, rounded: Bool = false) -> UIImage {
    let maxSize = CPListItem.maximumImageSize

    let squareSize = min(maxSize.width, maxSize.height)
    let targetSize = CGSize(width: squareSize, height: squareSize)

    let renderer = UIGraphicsImageRenderer(size: targetSize)
    return renderer.image { _ in
        if rounded {
            let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: targetSize), cornerRadius: DesignTokens.radius8)
            path.addClip()
        }

        drawAspectFill(image, in: CGRect(origin: .zero, size: targetSize))
    }
}

/// aspect-fill 绘制：列表行封面（本文件）与播放页页头缩略图（CarPlay+PlayerPage.swift）共用，
/// 「封面怎么裁」只有这一份实现。
@MainActor
func drawAspectFill(_ image: UIImage, in rect: CGRect) {
    let imageSize = image.size
    let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
    let scaledWidth = imageSize.width * scale
    let scaledHeight = imageSize.height * scale
    let x = rect.midX - scaledWidth / 2
    let y = rect.midY - scaledHeight / 2

    image.draw(in: CGRect(x: x, y: y, width: scaledWidth, height: scaledHeight))
}

@MainActor
func loadCustomPlaylistCover(for playlist: Playlist) -> UIImage? {
    // 解析走唯一入口；读不到**申报**（CarPlay 没有披露面板，但计数与诊断同样要记，
    // 用户回到手机设置页能看到「有 N 个歌单的自定义封面读不到」）。
    let key = PlaylistCoverResolver.playlistKey(id: playlist.id, slug: playlist.slug)
    switch PlaylistCoverResolver.resolve(customCoverImagePath: playlist.customCoverImagePath) {
    case .none:
        PlaylistCoverLoadFailuresStore.shared.clear(playlistKey: key)
        return nil
    case let .unavailable(reason):
        PlaylistCoverLoadFailuresStore.shared.record(
            playlistKey: key,
            path: playlist.customCoverImagePath ?? "",
            reason: reason
        )
        return nil
    case let .available(fileURL):
        guard let data = try? Data(contentsOf: fileURL),
              let image = UIImage(data: data) else {
            PlaylistCoverLoadFailuresStore.shared.record(
                playlistKey: key,
                path: playlist.customCoverImagePath ?? "",
                reason: PlaylistCoverResolver.Reason.decodeFailed
            )
            return nil
        }
        PlaylistCoverLoadFailuresStore.shared.clear(playlistKey: key)
        return image
    }
}

@MainActor
func createPlaylistCollageImage(from artworks: [UIImage]) -> UIImage? {
    guard !artworks.isEmpty else { return nil }

    let maxSize = CPListItem.maximumImageSize
    let squareSize = min(maxSize.width, maxSize.height)
    let targetSize = CGSize(width: squareSize, height: squareSize)
    let tileSize = squareSize / 2

    let renderer = UIGraphicsImageRenderer(size: targetSize)
    return renderer.image { _ in
        let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: targetSize), cornerRadius: DesignTokens.radius8)
        path.addClip()

        UIColor.systemGray5.setFill()
        UIRectFill(CGRect(origin: .zero, size: targetSize))

        for index in 0 ..< 4 {
            let image = artworks[index % artworks.count]
            let origin = CGPoint(
                x: index.isMultiple(of: 2) ? 0 : tileSize,
                y: index < 2 ? 0 : tileSize
            )
            drawAspectFill(image, in: CGRect(origin: origin, size: CGSize(width: tileSize, height: tileSize)))
        }
    }
}

/// 曲目封面拼贴：按顺序取前若干首（按 stableId 去重）的封面拼成 2×2；
/// 一张都取不到时返回 nil，调用方保留占位图。用户歌单与自动歌单共用本实现。
@MainActor
func loadPlaylistCollageArtwork(from tracks: [Track], limit: Int = 4) async -> UIImage? {
    guard limit > 0 else { return nil }

    var artworks: [UIImage] = []
    var seenStableIds = Set<String>()

    for track in tracks where artworks.count < limit {
        guard !seenStableIds.contains(track.stableId) else { continue }
        seenStableIds.insert(track.stableId)

        if let artwork = await ArtworkManager.shared.getArtwork(for: track) {
            artworks.append(artwork)
        }
    }

    return createPlaylistCollageImage(from: artworks)
}

@MainActor
func createPlaceholderImage(systemName: String = "music.note") -> UIImage {
    let size = CPListItem.maximumImageSize
    let renderer = UIGraphicsImageRenderer(size: size)

    return renderer.image { _ in
        let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: DesignTokens.radius8)
        UIColor.systemGray5.setFill()
        path.fill()

        let iconSize: CGFloat = size.width * 0.5
        let iconRect = CGRect(
            x: (size.width - iconSize) / 2,
            y: (size.height - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )

        if let musicIcon = UIImage(systemName: systemName)?.withConfiguration(
            UIImage.SymbolConfiguration(pointSize: iconSize * 0.6, weight: .medium)
        ) {
            UIColor.systemGray3.setFill()
            musicIcon.draw(in: iconRect, blendMode: .normal, alpha: 1.0)
        }
    }
}
