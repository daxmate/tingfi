//
//  DatabaseManager+AlbumMerge.swift
//  TingFi
//
//  多碟合并的数据库写入点（T15）。纯识别逻辑在 MultiDiscGrouping；本文件只做：
//    · multiDiscSuggestions() — 从库里取专辑 + 曲目数，交给纯逻辑生成建议
//    · mergeAlbums(...)       — 单事务把成员专辑的曲目归属改到目标专辑，返回撤销记录
//    · undoAlbumMerge(...)    — 按撤销记录把曲目归属改回去（必要时重建被删的专辑行）
//
//  合并不碰任何音频文件；只改 track.album_id / album_artist_link / album 行。
//

import Foundation
import GRDB

enum AlbumMergeError: Error, LocalizedError {
    case albumNotFound(Int64)
    case noMembers

    var errorDescription: String? {
        switch self {
        case let .albumNotFound(id): return "album_merge_album_not_found".localized(with: id)
        case .noMembers: return "album_merge_no_members".localized
        }
    }
}

extension DatabaseManager {
    /// 曲库里的多碟合并建议（只读）。
    func multiDiscSuggestions() throws -> [MultiDiscMergeSuggestion] {
        try read { db in
            let albums = try Album.fetchAll(db)
            let counts = try Row.fetchAll(
                db,
                sql: "SELECT album_id, COUNT(*) AS c FROM track WHERE album_id IS NOT NULL GROUP BY album_id"
            )
            var trackCounts: [Int64: Int] = [:]
            for row in counts {
                let albumId: Int64 = row["album_id"]
                let count: Int = row["c"]
                trackCounts[albumId] = count
            }
            let candidates = albums.compactMap { album -> MultiDiscAlbumCandidate? in
                guard let id = album.id else { return nil }
                return MultiDiscAlbumCandidate(
                    albumId: id,
                    title: album.title,
                    artistKey: MultiDiscNaming.artistKey(albumArtist: album.albumArtist, artistId: album.artistId),
                    trackCount: trackCounts[id] ?? 0
                )
            }
            return MultiDiscGrouping.suggestions(from: candidates)
        }
    }

    /// 执行合并：成员专辑的曲目全部改挂到目标专辑，成员专辑行与 album_artist_link 一并清理。
    /// 返回的撤销记录由调用方持久化（AlbumMergeUndoStore）。
    @discardableResult
    func mergeAlbums(
        targetAlbumId: Int64,
        memberAlbumIds: [Int64],
        mergedTitle: String? = nil,
        createdAt: Date = Date()
    ) throws -> AlbumMergeUndoRecord {
        try write { db in
            guard let target = try Album.fetchOne(db, key: targetAlbumId) else {
                throw AlbumMergeError.albumNotFound(targetAlbumId)
            }
            var seen = Set<Int64>()
            let members = memberAlbumIds.filter { $0 != targetAlbumId && seen.insert($0).inserted }
            guard !members.isEmpty else { throw AlbumMergeError.noMembers }

            var memberAlbums: [AlbumMergeUndoRecord.MemberAlbum] = []
            var moves: [AlbumMergeUndoRecord.TrackMove] = []

            for memberId in members {
                guard let album = try Album.fetchOne(db, key: memberId) else { continue }
                let artistIds = try Int64.fetchAll(
                    db,
                    sql: "SELECT artist_id FROM album_artist_link WHERE album_id = ?",
                    arguments: [memberId]
                )
                let trackIds = try String.fetchAll(
                    db,
                    sql: "SELECT stable_id FROM track WHERE album_id = ?",
                    arguments: [memberId]
                )
                memberAlbums.append(AlbumMergeUndoRecord.MemberAlbum(
                    id: memberId,
                    title: album.title,
                    artistId: album.artistId,
                    year: album.year,
                    albumArtist: album.albumArtist,
                    artistIds: artistIds
                ))
                moves.append(contentsOf: trackIds.map {
                    AlbumMergeUndoRecord.TrackMove(stableId: $0, albumId: memberId)
                })

                try db.execute(
                    sql: "UPDATE track SET album_id = ? WHERE album_id = ?",
                    arguments: [targetAlbumId, memberId]
                )
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO album_artist_link (album_id, artist_id, position)
                        SELECT ?, artist_id, position + 1000 FROM album_artist_link WHERE album_id = ?
                    """,
                    arguments: [targetAlbumId, memberId]
                )
                try db.execute(
                    sql: "DELETE FROM album_artist_link WHERE album_id = ?",
                    arguments: [memberId]
                )
                try db.execute(sql: "DELETE FROM album WHERE id = ?", arguments: [memberId])
            }

            guard !memberAlbums.isEmpty else { throw AlbumMergeError.noMembers }

            // 专辑名归一：目标专辑改写成去掉碟号标记的名字（撤销时还原原名）
            let originalTitle = target.title
            let normalizedTitle = mergedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let normalizedTitle, !normalizedTitle.isEmpty, normalizedTitle != originalTitle {
                try db.execute(
                    sql: "UPDATE album SET title = ? WHERE id = ?",
                    arguments: [normalizedTitle, targetAlbumId]
                )
            }

            return AlbumMergeUndoRecord(
                targetAlbumId: targetAlbumId,
                targetTitle: normalizedTitle.flatMap { $0.isEmpty ? nil : $0 } ?? originalTitle,
                targetOriginalTitle: originalTitle,
                memberAlbums: memberAlbums,
                moves: moves,
                createdAt: createdAt
            )
        }
    }

    /// 撤销一次合并：先把被删的成员专辑行恢复出来，再把曲目归属改回去。
    /// 若原 album id 已被别的专辑占用，则新建一行并把曲目改挂到新 id（不覆盖现有数据）。
    func undoAlbumMerge(_ record: AlbumMergeUndoRecord) throws {
        try write { db in
            var restoredIds: [Int64: Int64] = [:]
            for member in record.memberAlbums {
                let restoredId: Int64
                if try Album.fetchOne(db, key: member.id) == nil {
                    try db.execute(
                        sql: "INSERT INTO album (id, artist_id, title, year, album_artist) VALUES (?, ?, ?, ?, ?)",
                        arguments: [member.id, member.artistId, member.title, member.year, member.albumArtist]
                    )
                    restoredId = member.id
                } else {
                    let album = Album(
                        artistId: member.artistId,
                        title: member.title,
                        year: member.year,
                        albumArtist: member.albumArtist
                    )
                    restoredId = try album.insertAndFetch(db)?.id ?? member.id
                }
                restoredIds[member.id] = restoredId

                for artistId in member.artistIds {
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO album_artist_link (album_id, artist_id, position)
                            VALUES (?, ?, 0)
                        """,
                        arguments: [restoredId, artistId]
                    )
                }
            }

            try db.execute(
                sql: "UPDATE album SET title = ? WHERE id = ?",
                arguments: [record.targetOriginalTitle, record.targetAlbumId]
            )

            for move in record.moves {
                let albumId = restoredIds[move.albumId] ?? move.albumId
                try db.execute(
                    sql: "UPDATE track SET album_id = ? WHERE stable_id = ?",
                    arguments: [albumId, move.stableId]
                )
            }
        }
    }
}
