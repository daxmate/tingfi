//
//  PlayerEnginePlaybackRemote.swift
//  TingFi
//
//  T14（2026-12-11）Mac 播放引擎 → 遥控协议的唯一适配层。
//
//  约束：
//  - 命令执行只调用 PlayerEngine 现有入口（play/pause/togglePlayPause/nextTrack/
//    previousTrack/seek/setVolume/jumpToQueueIndex/playTrack）；本文件不改数据库。
//  - 搜索复用只读入口 LibraryReads.searchTracks（不新写 SQL）。
//  - 封面取缩略图复用 ArtworkManager.getThumbnail；按 stableId 缓存，避免 1s 推送
//    重复提取。
//  - 本文件是 SyncPlaybackCommandExecuting 的**唯一**生产 conformance（形状契约测试守）。
//

#if os(macOS)
    import AppKit
    import Foundation

    @MainActor
    final class PlayerEnginePlaybackRemote: SyncPlaybackCommandExecuting {
        private let engine: PlayerEngine
        private var artworkCache: [String: Data] = [:]
        private var artworkMisses: Set<String> = []
        private var albumTitles: [Int64: String] = [:]
        private var albumTitlesLoadedAt = Date.distantPast
        private static let albumTitlesTTL: TimeInterval = 60

        init(engine: PlayerEngine = .shared) {
            self.engine = engine
        }

        // MARK: - 状态快照

        func makeSnapshot(maxQueueItems: Int, includeArtwork: Bool) async -> SyncPlaybackState {
            let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
            guard let current = engine.currentTrack else {
                return SyncPlaybackState(
                    currentTrack: nil,
                    position: 0,
                    isPlaying: false,
                    volume: engine.volume,
                    queue: SyncPlaybackQueueWindow.make(
                        items: [],
                        currentIndex: nil,
                        maxItems: maxQueueItems
                    ),
                    updatedAtMillis: nowMillis
                )
            }

            let queueTracks = engine.playbackQueue
            let queueWindow = SyncPlaybackQueueWindow.make(
                items: queueTracks.map { track in
                    makeTrack(track, includeArtwork: false)
                },
                currentIndex: engine.currentIndex,
                maxItems: maxQueueItems
            )
            var currentTrack = makeTrack(current, includeArtwork: false)
            if includeArtwork {
                currentTrack.artworkJPEG = await artworkJPEG(for: current)
            }
            return SyncPlaybackState(
                currentTrack: currentTrack,
                position: engine.playbackTime,
                isPlaying: engine.isPlaying,
                volume: engine.volume,
                queue: queueWindow,
                updatedAtMillis: nowMillis
            )
        }

        // MARK: - 命令执行

        func execute(_ command: SyncPlaybackCommand) async -> SyncPlaybackExecutionResult {
            switch command {
            case .hello, .fetchQueue, .searchLibrary:
                return .applied
            case .toggle:
                engine.togglePlayPause()
                return .applied
            case .play:
                engine.play()
                return .applied
            case .pause:
                engine.pause()
                return .applied
            case .next:
                await engine.nextTrack()
                return .applied
            case .previous:
                await engine.previousTrack()
                return .applied
            case let .seek(seconds):
                await engine.seek(to: seconds)
                return .applied
            case let .setVolume(volume):
                engine.setVolume(volume)
                return .applied
            case let .jumpToQueueIndex(index):
                guard index >= 0, index < engine.playbackQueue.count else {
                    return .invalidArgument
                }
                await engine.jumpToQueueIndex(index)
                return .applied
            case let .playTrack(stableID, queueStableIDs):
                guard let track = try? LibraryReads.track(stableId: stableID) else {
                    return .notFound
                }
                let ids = SyncPlaybackQueuePlan.resolvedIDs(
                    mainStableID: track.stableId,
                    requested: queueStableIDs
                )
                var queue = (try? LibraryReads.tracksPreservingOrder(stableIds: ids)) ?? []
                if !queue.contains(where: { $0.stableId == track.stableId }) {
                    queue.insert(track, at: 0)
                }
                if queue.count > 1 {
                    await engine.playTrack(track, queue: queue)
                } else {
                    await engine.playTrack(track)
                }
                return .applied
            }
        }

        // MARK: - 搜索

        func search(query: String, limit: Int) -> [SyncPlaybackTrack] {
            guard let tracks = try? LibraryReads.searchTracks(query: query, limit: limit) else {
                return []
            }
            return tracks.map { makeTrack($0, includeArtwork: false) }
        }

        // MARK: - 曲目映射

        private func makeTrack(_ track: Track, includeArtwork: Bool) -> SyncPlaybackTrack {
            let artist = try? LibraryReads.artistDisplayName(
                forTrackStableId: track.stableId,
                fallbackArtistId: track.artistId
            )
            let album = track.albumId.flatMap { albumTitle(id: $0) }
            let duration: Double = {
                if let ms = track.durationMs, ms > 0 { return Double(ms) / 1000 }
                return 0
            }()
            return SyncPlaybackTrack(
                stableID: track.stableId,
                title: track.title,
                artist: artist ?? nil,
                album: album,
                duration: duration,
                artworkJPEG: nil
            )
        }

        private func albumTitle(id: Int64) -> String? {
            if Date().timeIntervalSince(albumTitlesLoadedAt) > Self.albumTitlesTTL {
                albumTitles = (try? LibraryReads.albumTitlesById()) ?? [:]
                albumTitlesLoadedAt = Date()
            }
            return albumTitles[id]
        }

        private func artworkJPEG(for track: Track) async -> Data? {
            if let cached = artworkCache[track.stableId] { return cached }
            if artworkMisses.contains(track.stableId) { return nil }
            guard let image = await ArtworkManager.shared.getThumbnail(for: track, maxPixelSize: 160) else {
                artworkMisses.insert(track.stableId)
                return nil
            }
            guard let data = Self.jpegData(from: image) else {
                artworkMisses.insert(track.stableId)
                return nil
            }
            if artworkCache.count >= 64 {
                artworkCache.removeAll(keepingCapacity: true)
            }
            artworkCache[track.stableId] = data
            return data
        }

        private static func jpegData(from image: NSImage) -> Data? {
            guard let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff)
            else { return nil }
            return rep.representation(
                using: .jpeg,
                properties: [.compressionFactor: 0.7]
            )
        }
    }
#endif
