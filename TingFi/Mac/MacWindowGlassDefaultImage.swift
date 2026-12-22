//
//  MacWindowGlassDefaultImage.swift
//  TingFi
//  TingFiMac target only.
//
//  无封面兜底底图（深色 App 图标）的唯一取图入口（2026-12-22）。
//  运行期优先 NSApp.applicationIconImage；取不到再退 AppLogo 资源。
//  图片实例缓存一次，保证 ArtworkBlurCache 的源封面身份（ObjectIdentifier）稳定。
//

import AppKit

@MainActor
enum MacWindowGlassDefaultImage {
    private static let cached: ArtworkImage? = {
        if let icon = NSApp?.applicationIconImage {
            return icon
        }
        return NSImage(named: "AppLogo")
    }()

    static func image() -> ArtworkImage? {
        cached
    }
}
