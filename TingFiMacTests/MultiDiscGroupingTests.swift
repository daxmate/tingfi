//
//  MultiDiscGroupingTests.swift
//  TingFiMacTests
//
//  T15 多碟合并纯逻辑测试：命名识别 / 归一 / 歧义 / 组内排序 / 撤销记录往返。
//

import XCTest

final class MultiDiscGroupingTests: XCTestCase {
    // MARK: - 命名识别（真实写法）

    func testParsesCommonMultiDiscNames() {
        let cases: [(String, String, Int)] = [
            ("Album (Disc 1)", "Album", 1),
            ("Album (Disc 2)", "Album", 2),
            ("Album - Disc 1", "Album", 1),
            ("Album CD1", "Album", 1),
            ("Album [Disc 2]", "Album", 2),
            ("专辑 (Disc1)", "专辑", 1),
            ("专辑（Disc 1）", "专辑", 1),
            ("专辑【碟 2】", "专辑", 2),
            ("Album disc 3", "Album", 3),
            ("Album (CD 2)", "Album", 2),
            ("Album – Disc 4", "Album", 4),
            ("Album - DISK 5", "Album", 5),
            ("Album CD-2", "Album", 2),
            ("Ａｌｂｕｍ（ＤＩＳＣ１）", "Ａｌｂｕｍ", 1),
            ("Album   (Disc 1)", "Album", 1),
        ]
        for (input, expectedBase, expectedDisc) in cases {
            let parsed = MultiDiscNaming.parse(input)
            XCTAssertEqual(parsed?.base, expectedBase, "base for \(input)")
            XCTAssertEqual(parsed?.disc, expectedDisc, "disc for \(input)")
        }
    }

    func testIgnoresNonDiscTitles() {
        let nonDisc = [
            "Album",
            "Album (Deluxe Edition)",
            "Album Disc",
            "Album 2",
            "Album (Disc 1) Live",
            "Disc 1",
            "",
            "   ",
        ]
        for input in nonDisc {
            XCTAssertNil(MultiDiscNaming.parse(input), "should not parse: \(input)")
        }
    }

    func testComparisonKeyIsCaseAndWidthInsensitive() {
        XCTAssertEqual(
            MultiDiscNaming.comparisonKey("ＡＢＣ  Album"),
            MultiDiscNaming.comparisonKey("abc album")
        )
    }

    // MARK: - 建议分组

    private func candidate(_ id: Int64, _ title: String, artist: String? = "Artist", tracks: Int = 10) -> MultiDiscAlbumCandidate {
        MultiDiscAlbumCandidate(albumId: id, title: title, artistKey: artist, trackCount: tracks)
    }

    func testGroupsSameArtistAndNormalizedName() {
        let suggestions = MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)"),
            candidate(2, "Album (Disc 2)"),
            candidate(3, "Album CD1"),
            candidate(4, "Other Album (Disc 1)"),
        ])
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions.first?.members.map(\.id), [1, 3, 2])
        XCTAssertEqual(suggestions.first?.totalTrackCount, 30)
    }

    func testDoesNotGroupAcrossArtists() {
        let suggestions = MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)", artist: "Artist A"),
            candidate(2, "Album (Disc 2)", artist: "Artist B"),
        ])
        XCTAssertTrue(suggestions.isEmpty)
    }

    func testDoesNotGroupSingleMemberOrMissingArtist() {
        XCTAssertTrue(MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)"),
        ]).isEmpty)

        XCTAssertTrue(MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)", artist: nil),
            candidate(2, "Album (Disc 2)", artist: nil),
        ]).isEmpty)
    }

    func testTargetPrefersMostTracksThenSmallestId() {
        let suggestions = MultiDiscGrouping.suggestions(from: [
            candidate(7, "Album (Disc 1)", tracks: 5),
            candidate(9, "Album (Disc 2)", tracks: 12),
        ])
        XCTAssertEqual(suggestions.first?.targetAlbumId, 9)

        let tied = MultiDiscGrouping.suggestions(from: [
            candidate(7, "Album (Disc 1)", tracks: 5),
            candidate(9, "Album (Disc 2)", tracks: 5),
        ])
        XCTAssertEqual(tied.first?.targetAlbumId, 7)
    }

    // MARK: - 歧义

    func testFlagsConflictWithExistingBaseAlbum() {
        let suggestions = MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)"),
            candidate(2, "Album (Disc 2)"),
            candidate(3, "Album"),
        ])
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertTrue(suggestions[0].isAmbiguous)
        XCTAssertTrue(suggestions[0].ambiguities.contains(.existingAlbumConflict("Album")))
    }

    func testFlagsDuplicateDiscNumbers() {
        let suggestions = MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)"),
            candidate(2, "Album CD1"),
        ])
        XCTAssertEqual(suggestions.first?.ambiguities, [.duplicateDiscNumber(1)])
    }

    func testConflictIsScopedToSameArtist() {
        let suggestions = MultiDiscGrouping.suggestions(from: [
            candidate(1, "Album (Disc 1)", artist: "Artist A"),
            candidate(2, "Album (Disc 2)", artist: "Artist A"),
            candidate(3, "Album", artist: "Artist B"),
        ])
        XCTAssertEqual(suggestions.first?.isAmbiguous, false)
    }

    // MARK: - 排序

    private struct Row: Equatable {
        let name: String
        let disc: Int?
        let track: Int?
    }

    func testTrackOrderByDiscThenTrackWithUnknownLast() {
        let rows = [
            Row(name: "unknown-disc-1", disc: nil, track: 9),
            Row(name: "d2t1", disc: 2, track: 1),
            Row(name: "d1t2", disc: 1, track: 2),
            Row(name: "unknown-disc-2", disc: nil, track: 1),
            Row(name: "d1t1", disc: 1, track: 1),
            Row(name: "d2-unknown-track", disc: 2, track: nil),
        ]
        let ordered = AlbumTrackOrder.sorted(rows, discNumber: \.disc, trackNumber: \.track)
        XCTAssertEqual(ordered.map(\.name), [
            "d1t1",
            "d1t2",
            "d2t1",
            "d2-unknown-track",
            "unknown-disc-1",
            "unknown-disc-2",
        ])
    }

    // MARK: - 撤销记录往返

    func testUndoRecordRoundTripsThroughStore() throws {
        let suite = "MultiDiscGroupingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AlbumMergeUndoStore(defaults: defaults)
        XCTAssertNil(store.load())

        let record = AlbumMergeUndoRecord(
            targetAlbumId: 10,
            targetTitle: "Album",
            targetOriginalTitle: "Album (Disc 1)",
            memberAlbums: [
                .init(id: 11, title: "Album (Disc 2)", artistId: 3, year: 1999, albumArtist: "Artist", artistIds: [3, 4]),
            ],
            moves: [
                .init(stableId: "track-1", albumId: 11),
            ],
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        store.save(record)
        XCTAssertEqual(store.load(), record)

        store.clear()
        XCTAssertNil(store.load())
    }
}
