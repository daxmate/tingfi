//
//  PlayerEngine+MacWidget.swift
//  TingFi
//
//  macOS 桌面小组件的写侧（T8）。替换 PlayerEngine+NowPlaying+Mac.swift 里
//  原先「WidgetKit is iOS-only」的空实现。
//
//  触发点沿用既有 updateWidgetData() 调用（切歌 / 播放暂停 / 队列变化 / seek），
//  不在播放定时器里逐秒调用；位置类重复触发再按 MacWidgetWriteThrottle 节流。
//
#if os(macOS)
    import AppKit
    import CoreImage
    import Foundation
    import ImageIO
    import UniformTypeIdentifiers
    import WidgetKit

    extension PlayerEngine {
        func updateWidgetData() {
            MacWidgetSnapshotPublisher.shared.requestUpdate(from: self)
        }
    }

    // MARK: - 快照发布

    @MainActor
    final class MacWidgetSnapshotPublisher {
        static let shared = MacWidgetSnapshotPublisher()

        private var throttle = MacWidgetWriteThrottle()
        private var lastTrackId: String?
        private var lastIsPlaying: Bool?
        private var lastQueueSignature: String?
        private var artworkTrackId: String?
        private var backdropTrackId: String?

        private init() {}

        // MARK: 触发判定

        func requestUpdate(from engine: PlayerEngine) {
            let trackId = engine.currentTrack?.stableId ?? ""
            let signature = queueSignature(engine)
            let reason: MacWidgetUpdateReason
            if trackId != lastTrackId {
                reason = .trackChange
            } else if engine.isPlaying != lastIsPlaying {
                reason = .playPause
            } else if signature != lastQueueSignature {
                reason = .queueChange
            } else {
                reason = .position
            }

            lastTrackId = trackId
            lastIsPlaying = engine.isPlaying
            lastQueueSignature = signature

            let now = Date()
            guard throttle.shouldWrite(reason: reason, at: now) else { return }
            throttle.markWritten(at: now)

            Task { await self.publish(engine, reason: reason) }
        }

        // MARK: 写盘

        private func publish(_ engine: PlayerEngine, reason: MacWidgetUpdateReason) async {
            guard let store = MacWidgetStore.resolve() else {
                AppLog.warn(.general, "⚠️ MacWidget: 共享容器不可用，跳过快照写入")
                return
            }
            guard let track = engine.currentTrack else {
                clear(store)
                return
            }

            let trackId = track.stableId
            var artworkWritten = false
            var backdropWritten = false
            var artworkFileName: String? = store.hasArtwork ? MacWidgetStore.artworkFileName : nil
            var backdropFileName: String? = store.hasBackdrop ? MacWidgetStore.backdropFileName : nil

            // 封面 / 毛玻璃底图只在换曲、上次没取到图或缺底图时重新生成
            // （位置类写入不重复解码大图，也不重复模糊）。
            if artworkTrackId != trackId || artworkFileName == nil || backdropFileName == nil {
                let image = await ArtworkManager.shared.getThumbnail(for: track, maxPixelSize: 512)
                if let image, let data = Self.jpegData(from: image) {
                    do {
                        try store.writeArtwork(data)
                        artworkWritten = true
                        artworkFileName = MacWidgetStore.artworkFileName
                        artworkTrackId = trackId
                    } catch {
                        AppLog.error(.general, "❌ MacWidget: 封面写盘失败 - \(error)")
                    }
                    // 毛玻璃底图：复用 App 播放页同一套预渲染（ArtworkBlurCache.render：
                    // 缩到 320px → CIGaussianBlur 28 → 饱和 1.9 / 亮度 -0.06），再压成 ≤200KB JPEG。
                    if let backdrop = Self.backdropJPEGData(from: image) {
                        do {
                            try store.writeBackdrop(backdrop)
                            backdropWritten = true
                            backdropFileName = MacWidgetStore.backdropFileName
                            backdropTrackId = trackId
                        } catch {
                            AppLog.error(.general, "❌ MacWidget: 毛玻璃底图写盘失败 - \(error)")
                        }
                    } else {
                        store.removeBackdrop()
                        backdropFileName = nil
                        backdropTrackId = nil
                    }
                } else {
                    store.removeArtwork()
                    artworkFileName = nil
                    artworkTrackId = nil
                    store.removeBackdrop()
                    backdropFileName = nil
                    backdropTrackId = nil
                }
            }

            // 两次 await 期间可能已切歌：旧曲写进去会一直留在小组件上。
            guard engine.currentTrack?.stableId == trackId else {
                AppLog.warn(.general, "↩️ MacWidget 更新丢弃：\(track.displayTitle) 已不是当前曲目")
                return
            }

            let preview = queuePreview(engine)
            let snapshot = MacWidgetSnapshot(
                trackId: trackId,
                title: track.displayTitle,
                artist: artistName(for: track),
                album: albumTitle(for: track),
                durationSeconds: durationSeconds(for: track, engine: engine),
                positionSeconds: max(0, engine.playbackTime),
                isPlaying: engine.isPlaying,
                updatedAt: Date(),
                artworkFileName: artworkFileName,
                backdropFileName: backdropFileName,
                upNext: preview.items,
                upNextTotalCount: preview.totalCount
            )

            do {
                try store.save(snapshot)
            } catch {
                AppLog.error(.general, "❌ MacWidget: 快照写盘失败 - \(error)")
                return
            }
            if reason == .trackChange || artworkWritten || backdropWritten {
                AppLog.info(.general, "🖥️ MacWidget: \(snapshot.title) · 接下来 \(preview.items.count)/\(preview.totalCount) 首")
            }
            WidgetCenter.shared.reloadTimelines(ofKind: MacWidgetKind.player)
        }

        /// 无正在播放：写空态并清封面，绝不保留上一首。
        private func clear(_ store: MacWidgetStore) {
            store.removeArtwork()
            store.removeBackdrop()
            do {
                try store.save(.empty)
            } catch {
                AppLog.error(.general, "❌ MacWidget: 空态写盘失败 - \(error)")
                return
            }
            artworkTrackId = nil
            backdropTrackId = nil
            WidgetCenter.shared.reloadTimelines(ofKind: MacWidgetKind.player)
        }

        // MARK: 取数

        private func queueSignature(_ engine: PlayerEngine) -> String {
            "\(engine.currentIndex)/\(engine.playbackQueue.count)/\(engine.playbackQueue.last?.stableId ?? "")"
        }

        private func queuePreview(_ engine: PlayerEngine) -> (items: [MacWidgetUpNextItem], totalCount: Int) {
            guard engine.currentIndex >= 0, engine.currentIndex < engine.playbackQueue.count else {
                return ([], 0)
            }
            let upcoming = engine.playbackQueue.dropFirst(engine.currentIndex + 1)
            let mapped = upcoming.map { queued in
                MacWidgetUpNextItem(
                    title: queued.displayTitle,
                    artist: artistName(for: queued),
                    durationSeconds: queued.durationMs.map { Double($0) / 1000 },
                    stableId: queued.stableId
                )
            }
            let truncated = MacWidgetQueuePreview.truncate(mapped)
            return (truncated.items, upcoming.count)
        }

        private func artistName(for track: Track) -> String {
            let resolved = (try? DatabaseManager.shared.getArtistDisplayName(
                forTrackStableId: track.stableId,
                fallbackArtistId: track.artistId
            )) ?? nil
            guard let resolved, !resolved.isEmpty else { return Localized.unknownArtist }
            return resolved
        }

        private func albumTitle(for track: Track) -> String? {
            guard let albumId = track.albumId else { return nil }
            return try? DatabaseManager.shared.read { db in
                try Album.fetchOne(db, key: albumId)?.title
            }
        }

        private func durationSeconds(for track: Track, engine: PlayerEngine) -> Double {
            if engine.duration > 0 { return engine.duration }
            guard let milliseconds = track.durationMs else { return 0 }
            return Double(milliseconds) / 1000
        }

        // MARK: 封面编码（≤512px / ≤512KB）

        static let artworkMaxBytes = 512 * 1024
        static let artworkMaxPixelSize: CGFloat = 512
        static let backdropMaxBytes = 200 * 1024

        /// 极限降采样 + JPEG 质量回退，产物一定落在任务上限内；仍超限则放弃（显示占位图）。
        static func jpegData(from image: NSImage) -> Data? {
            for pixelSize in [artworkMaxPixelSize, 384, 256] {
                let scaled = ArtworkManager.downsampled(image, maxPixelSize: pixelSize)
                for quality in [0.8, 0.6, 0.4] as [CGFloat] {
                    guard let data = encodeJPEG(scaled, quality: quality) else { continue }
                    if data.count <= artworkMaxBytes { return data }
                }
            }
            return nil
        }

        // MARK: 毛玻璃底图（复用 App 播放页 ArtworkBlurCache 的预渲染）

        /// 当前封面 → 毛玻璃小图 JPEG（≤200KB）；模糊观感与 App 播放页玻璃背景同一套参数。
        static func backdropJPEGData(from image: NSImage) -> Data? {
            let context = CIContext(options: [.useSoftwareRenderer: false])
            guard let blurred = ArtworkBlurCache.render(source: image, context: context) else { return nil }
            for quality in [0.7, 0.55, 0.4, 0.25] as [CGFloat] {
                guard let data = encodeJPEG(blurred, quality: quality) else { continue }
                if data.count <= backdropMaxBytes { return data }
            }
            return nil
        }

        private static func encodeJPEG(_ image: NSImage, quality: CGFloat) -> Data? {
            guard let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let cgImage = bitmap.cgImage else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
            CGImageDestinationAddImage(destination, cgImage, options)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }
#endif
