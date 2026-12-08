//
//  CueMigrationTests.swift
//  TingFiTests
//
//  B2 CUE 分轨：老库 track 表补 4 个可空列（cue_source_path / cue_track_no /
//  start_offset / end_offset）。要求：幂等、旧行零改写（可读、新列为 NULL）。
//

import Foundation
import GRDB
import Testing

@testable import TingFi
struct CueMigrationTests {
    /// 旧版 track 表（无 CUE 列）。
    private static let legacyTrackDDL = """
    CREATE TABLE track (
        id INTEGER PRIMARY KEY,
        stable_id TEXT NOT NULL UNIQUE,
        album_id INTEGER,
        artist_id INTEGER,
        title TEXT NOT NULL,
        genre TEXT,
        track_no INTEGER,
        disc_no INTEGER,
        duration_ms INTEGER,
        sample_rate INTEGER,
        bit_depth INTEGER,
        channels INTEGER,
        path TEXT NOT NULL,
        file_size INTEGER,
        modification_date INTEGER,
        content_hash TEXT,
        replaygain_track_gain REAL,
        replaygain_album_gain REAL,
        replaygain_track_peak REAL,
        replaygain_album_peak REAL,
        has_embedded_art INTEGER DEFAULT 0,
        is_offline INTEGER DEFAULT 0
    )
    """

    @Test("老库补列：连跑两次幂等，四列齐全")
    func addsColumnsIdempotently() throws {
        let dbQueue = try DatabaseQueue()
        try dbQueue.write { db in
            try db.execute(sql: Self.legacyTrackDDL)
            try DatabaseManager.addTrackCueColumnsIfNeeded(db)
            try DatabaseManager.addTrackCueColumnsIfNeeded(db)

            let columns = try Set(db.columns(in: "track").map(\.name))
            #expect(columns.contains("cue_source_path"))
            #expect(columns.contains("cue_track_no"))
            #expect(columns.contains("start_offset"))
            #expect(columns.contains("end_offset"))
        }
    }

    @Test("升级不丢数据：旧行仍可读，新列默认 NULL")
    func legacyRowsSurvive() throws {
        let dbQueue = try DatabaseQueue()
        try dbQueue.write { db in
            try db.execute(sql: Self.legacyTrackDDL)
            try db.execute(
                sql: """
                INSERT INTO track (stable_id, title, path, duration_ms)
                VALUES ('old-id', 'Old Song', 'old.flac', 123000)
                """
            )
            try DatabaseManager.addTrackCueColumnsIfNeeded(db)

            let track = try Track.filter(Column("stable_id") == "old-id").fetchOne(db)
            #expect(track?.title == "Old Song")
            #expect(track?.durationMs == 123_000)
            #expect(track?.cueSourcePath == nil)
            #expect(track?.cueTrackNo == nil)
            #expect(track?.startOffset == nil)
            #expect(track?.endOffset == nil)
        }
    }

    @Test("补列后写入 / 读回虚拟曲目窗口")
    func writeAndReadWindow() throws {
        let dbQueue = try DatabaseQueue()
        try dbQueue.write { db in
            try db.execute(sql: Self.legacyTrackDDL)
            try DatabaseManager.addTrackCueColumnsIfNeeded(db)
            try db.execute(
                sql: """
                INSERT INTO track (stable_id, title, path, cue_source_path, cue_track_no, start_offset, end_offset)
                VALUES ('cue-id', 'Part 1', 'album.flac', 'album.cue', 1, 0, 212.5)
                """
            )
            let track = try Track.filter(Column("stable_id") == "cue-id").fetchOne(db)
            #expect(track?.cueSourcePath == "album.cue")
            #expect(track?.cueTrackNo == 1)
            #expect(track?.startOffset == 0)
            #expect(track?.endOffset == 212.5)
        }
    }
}
