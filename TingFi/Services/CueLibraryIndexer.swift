//
//  CueLibraryIndexer.swift
//  TingFi
//
//  CUE 虚拟曲目写库：把一份已解析的 cue（CueScanSheet）展开成 track 行。
//
//  唯一写入口 = 本文件（扫描侧调用）；解析与发现见 CueLibraryScanner。
//  幂等：stableId 由 cue 相对路径 + 轨道号派生，重复扫描是 UPDATE 不是 INSERT；
//  曲目数变少 / cue 被删由 prune 清理（不留孤儿）。
//

import Foundation

/// 一份 cue 写库的结果（扫描侧据此记进度 / 发通知）。
struct CueIndexResult: Equatable {
    var newTracks: [Track] = []
    var updatedCount = 0
    var removedCount = 0
    /// 本次落库的虚拟曲目 stableId（prune 用）。
    var stableIds: Set<String> = []

    var changedAnything: Bool { !newTracks.isEmpty || updatedCount > 0 || removedCount > 0 }
}

struct CueLibraryIndexer {
    let databaseManager: DatabaseManager
    let fileManager: FileManager

    init(databaseManager: DatabaseManager, fileManager: FileManager = .default) {
        self.databaseManager = databaseManager
        self.fileManager = fileManager
    }

    /// 展开一份 cue 并写库。失败只记录日志（不打断整轮扫描）。
    func index(_ scan: CueScanSheet) async -> CueIndexResult {
        var result = CueIndexResult()

        let cueStoredPath = LibraryRoot.storedPath(for: scan.cueURL, fileManager: fileManager)
        let albumTitle = nonEmpty(scan.sheet.title)
            ?? scan.cueURL.deletingPathExtension().lastPathComponent
        let albumPerformer = nonEmpty(scan.sheet.performer)
        let albumArtistName = albumPerformer ?? Localized.unknownArtist

        let albumArtist: Artist
        let album: Album
        do {
            albumArtist = try databaseManager.upsertArtist(name: albumArtistName)
            album = try databaseManager.upsertAlbum(
                title: albumTitle,
                artistId: albumArtist.id,
                year: scan.sheet.year,
                albumArtist: albumArtistName,
                candidateArtistIds: albumArtist.id.map { [$0] } ?? []
            )
            // 专辑艺人必须落进 album_artist_link：孤儿清理（cleanupOrphanedLibraryEntries）
            // 只认 track.artist_id / track_artist / album_artist_link 三处引用。
            // cue 里专辑 PERFORMER 常常和每首曲目 PERFORMER 不同（「群星专辑」），
            // 只挂 album.artist_id 的艺人会被当孤儿删掉，album.artist_id 的
            // ON DELETE CASCADE 随即删掉整张专辑，虚拟曲目的 album_id 被 SET NULL ——
            // 专辑页就再也找不到这张 cue 专辑了。普通扫描路径同样会写这张表
            // （LibraryIndexer.saveParsedFile → setAlbumArtists）。
            if let albumId = album.id {
                try databaseManager.setAlbumArtists(
                    albumId: albumId,
                    artistIds: [albumArtist.id].compactMap { $0 }
                )
            }
        } catch {
            AppLog.error(.general, "❌ CUE: 专辑/艺人入库失败（\(scan.cueURL.lastPathComponent)）：\(error)")
            return result
        }

        // 每个整轨文件只解析一次（时长 / 采样率 / 位深 / 声道 / 内嵌封面标记）。
        var metadataByPath: [String: AudioMetadata] = [:]
        for fileURL in Set(scan.tracks.map { $0.fileURL.standardizedFileURL.path }).sorted() {
            let url = URL(fileURLWithPath: fileURL)
            if let metadata = try? await AudioMetadataParser.parseMetadata(from: url) {
                metadataByPath[fileURL] = metadata
            }
        }

        for resolved in scan.tracks {
            let entry = resolved.entry
            let filePath = resolved.fileURL.standardizedFileURL.path
            let metadata = metadataByPath[filePath]
            let stableId = CueSheetParser.stableId(cueStoredPath: cueStoredPath, trackNumber: entry.number)

            do {
                let existing = try databaseManager.getTrack(byStableId: stableId)
                let trackArtist = try databaseManager.upsertArtist(
                    name: nonEmpty(entry.performer) ?? albumArtistName
                )
                let values = try? resolved.fileURL.resourceValues(
                    forKeys: [.fileSizeKey, .contentModificationDateKey]
                )
                let fileDurationMs = metadata?.durationMs
                let track = makeTrack(
                    TrackInput(
                        entry: entry,
                        stableId: stableId,
                        cueStoredPath: cueStoredPath,
                        albumId: album.id,
                        artistId: trackArtist.id,
                        genre: scan.sheet.genre,
                        fileDurationMs: fileDurationMs,
                        storedPath: LibraryRoot.storedPath(for: resolved.fileURL, fileManager: fileManager),
                        fileSize: values?.fileSize.map(Int64.init),
                        modificationDate: values?.contentModificationDate,
                        hasEmbeddedArt: metadata?.hasEmbeddedArt ?? false
                    ),
                    metadata: metadata
                )
                var toSave = track
                toSave.id = existing?.id
                try databaseManager.upsertTrack(toSave)
                try databaseManager.setTrackArtists(
                    trackStableId: stableId,
                    artistIds: [trackArtist.id].compactMap { $0 }
                )
                if existing == nil {
                    result.newTracks.append(toSave)
                } else {
                    result.updatedCount += 1
                }
                result.stableIds.insert(stableId)
            } catch {
                AppLog.error(.general, "❌ CUE: 曲目入库失败（\(scan.cueURL.lastPathComponent) #\(entry.number)）：\(error)")
            }
        }

        // 剪枝：同一 cue 里已不存在的曲目（cue 改短 / 轨道号变化）——重扫不留孤儿。
        if !result.stableIds.isEmpty {
            do {
                result.removedCount = try databaseManager.pruneCueTracks(
                    cueSourcePath: cueStoredPath,
                    keeping: result.stableIds
                )
            } catch {
                AppLog.warn(.general, "⚠️ CUE: 清理过期虚拟曲目失败：\(error)")
            }
        }

        return result
    }

    // MARK: - 组装

    /// 单曲组装入参（避免 12 参函数；字段与 track 行一一对应）。
    private struct TrackInput {
        let entry: CueTrack
        let stableId: String
        let cueStoredPath: String
        let albumId: Int64?
        let artistId: Int64?
        let genre: String?
        let fileDurationMs: Int?
        let storedPath: String
        let fileSize: Int64?
        let modificationDate: Date?
        let hasEmbeddedArt: Bool
    }

    private func makeTrack(_ input: TrackInput, metadata: AudioMetadata?) -> Track {
        let entry = input.entry
        let start = entry.startSeconds
        let end = entry.endSeconds
        let durationMs: Int? = {
            if let end {
                let value = Int(((end - start) * 1000).rounded())
                return value > 0 ? value : nil
            }
            guard let fileDurationMs = input.fileDurationMs else { return nil }
            let value = fileDurationMs - Int((start * 1000).rounded())
            return value > 0 ? value : nil
        }()
        return Track(
            stableId: input.stableId,
            albumId: input.albumId,
            artistId: input.artistId,
            title: nonEmpty(entry.title) ?? "Track \(entry.number)",
            genre: input.genre,
            trackNo: entry.number,
            discNo: nil,
            durationMs: durationMs,
            sampleRate: metadata?.sampleRate,
            bitDepth: metadata?.bitDepth,
            channels: metadata?.channels,
            path: input.storedPath,
            fileSize: input.fileSize,
            modificationDate: LibraryIndexer.modificationTimestamp(input.modificationDate),
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: input.hasEmbeddedArt,
            cueSourcePath: input.cueStoredPath,
            cueTrackNo: entry.number,
            startOffset: start,
            endOffset: end
        )
    }

    private func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
