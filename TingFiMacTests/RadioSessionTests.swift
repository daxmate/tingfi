//
//  RadioSessionTests.swift
//  TingFiMacTests
//
//  T13 种子电台：纯逻辑（出队硬约束 / 分批 / 模式 / 确定性 / 编解码）。
//  生产实现：TingFi/Services/RadioSession.swift（测试不复制规则）。
//

import Foundation
import XCTest

final class RadioSessionTests: XCTestCase {
    // MARK: - Fixtures

    private func track(
        _ id: String,
        artist: String,
        genre: String? = "rock",
        popularity: Double = 0.5,
        recent: Bool = false,
        blacklisted: Bool = false
    ) -> RadioTrack {
        RadioTrack(
            stableId: id,
            artistKey: artist,
            genreKey: genre,
            popularity: popularity,
            isRecentlyPlayed: recent,
            isBlacklisted: blacklisted
        )
    }

    private func library(_ tracks: [RadioTrack]) -> RadioLibrarySnapshot {
        RadioLibrarySnapshot(tracks: tracks)
    }

    private func makeSession(
        _ tracks: [RadioTrack],
        seedId: String = "seed",
        seedArtist: String = "a",
        seedGenre: String? = "rock",
        mode: RadioMode = .standard,
        randomSeed: UInt64 = 7
    ) -> RadioSession {
        var all = tracks
        if !all.contains(where: { $0.stableId == seedId }) {
            all.insert(track(seedId, artist: seedArtist, genre: seedGenre), at: 0)
        }
        return RadioSession.make(
            seedStableId: seedId,
            library: library(all),
            mode: mode,
            randomSeed: randomSeed
        )!
    }

    // MARK: - 硬约束

    func testArtistRunNeverExceedsTwoWhenCandidatesAllow() {
        // 同艺人的 10 首会排在最前；后面有足够多其他艺人（90 首），
        // 首批 30 首能在标准上限下取满，不会触发放宽到 3。
        var tracks: [RadioTrack] = []
        for offset in 0 ..< 10 {
            tracks.append(track("a\(offset)", artist: "a", genre: "rock"))
        }
        for offset in 0 ..< 90 {
            tracks.append(track("b\(offset)", artist: "other\(offset)", genre: "jazz"))
        }
        var session = makeSession(tracks)
        let batch = session.takeBatch(size: 30, excludingQueued: [])

        var artists: [String: String] = ["seed": "a"]
        for track in tracks {
            artists[track.stableId] = track.artistKey
        }
        let sequence = ["seed"] + batch
        var run = 0
        var last = ""
        for id in sequence {
            let artist = artists[id] ?? id
            if artist == last {
                run += 1
            } else {
                last = artist
                run = 1
            }
            XCTAssertLessThanOrEqual(run, 2, "同艺人连续超过 2：\(sequence.prefix(12))")
        }
        XCTAssertFalse(batch.isEmpty)
    }

    func testRelaxesArtistRunToThreeOnlyWhenCandidatesExhausted() {
        // 只有同艺人的 2 首可发：标准上限只能出 1 首，放宽到 3 才能出 2 首。
        let tracks = [track("a1", artist: "a"), track("a2", artist: "a")]
        var session = makeSession(tracks)
        let batch = session.takeBatch(size: 10, excludingQueued: [])
        XCTAssertEqual(Set(batch), Set(["a1", "a2"]))
        XCTAssertEqual(Array(session.issuedArtistKeys.suffix(3)), ["a", "a", "a"])
    }

    func testNeverRepeatsWithinSession() {
        var tracks: [RadioTrack] = []
        for index in 0 ..< 80 {
            tracks.append(track("t\(index)", artist: "artist\(index % 10)", genre: "g\(index % 5)"))
        }
        var session = makeSession(tracks)
        let first = session.takeBatch(size: 30, excludingQueued: [])
        let second = session.takeBatch(size: 30, excludingQueued: [])
        XCTAssertEqual(first.count, 30)
        XCTAssertEqual(second.count, 30)
        XCTAssertTrue(Set(first).isDisjoint(with: Set(second)), "会话内出现重复曲目")
        XCTAssertTrue(Set(first + second).count == 60)
    }

    func testExcludesQueuedTracks() {
        var tracks: [RadioTrack] = []
        for index in 0 ..< 40 {
            tracks.append(track("t\(index)", artist: "artist\(index % 6)"))
        }
        var session = makeSession(tracks)
        let queued = Set(session.candidatePool.prefix(6).map(\.stableId))
        let batch = session.takeBatch(size: 10, excludingQueued: queued)
        XCTAssertTrue(Set(batch).isDisjoint(with: queued))
    }

    func testExcludesRecentAndBlacklisted() {
        let tracks = [
            track("recent", artist: "a", recent: true),
            track("blocked", artist: "b", blacklisted: true),
            track("ok", artist: "c"),
        ]
        var session = makeSession(tracks)
        let batch = session.takeBatch(size: 10, excludingQueued: [])
        XCTAssertEqual(batch, ["ok"])
    }

    func testReturnsEmptyWhenCandidatesExhaustedAndDoesNotLoop() {
        let tracks = [track("a1", artist: "a"), track("a2", artist: "a")]
        var session = makeSession(tracks)
        XCTAssertEqual(session.takeBatch(size: 10, excludingQueued: []).count, 2)
        XCTAssertEqual(session.takeBatch(size: 10, excludingQueued: []), [])
        XCTAssertEqual(session.takeBatch(size: 10, excludingQueued: []), [])
    }

    func testSessionCapStopsAt200() {
        // 每首独立艺人：不受同艺人上限影响，单会话上限应精确命中 200。
        var tracks: [RadioTrack] = []
        for index in 0 ..< 260 {
            tracks.append(track("t\(index)", artist: "artist\(index)", genre: "g\(index % 4)"))
        }
        var session = makeSession(tracks)
        var total = 0
        while true {
            let batch = session.takeBatch(size: 30, excludingQueued: [])
            if batch.isEmpty { break }
            total += batch.count
        }
        // 种子占 1 个名额：后续批次合计 199 首，总发放 200 首。
        XCTAssertEqual(total, RadioSessionPolicy.maxSessionTracks - 1)
        XCTAssertEqual(session.totalIssued, RadioSessionPolicy.maxSessionTracks)
        XCTAssertTrue(session.isExhausted)
    }

    // MARK: - 模式

    func testMoreLikeBoostsSameArtistAndGenre() {
        let tracks = [
            track("same", artist: "a", genre: "rock", popularity: 0.9),
            track("other", artist: "b", genre: "jazz", popularity: 0.05),
        ]
        var like = makeSession(tracks, mode: .moreLike)
        XCTAssertEqual(like.takeBatch(size: 1, excludingQueued: []), ["same"])

        var standard = makeSession(tracks)
        XCTAssertEqual(standard.takeBatch(size: 1, excludingQueued: []), ["same"])
    }

    func testMoreObscurePrefersLowPopularity() {
        // 同风格的低热门度曲目：标准模式输给同艺人热门曲，冷门模式应翻上来。
        let tracks = [
            track("hit", artist: "a", genre: "rock", popularity: 0.95),
            track("deep", artist: "b", genre: "rock", popularity: 0.02),
        ]
        var obscure = makeSession(tracks, mode: .moreObscure)
        XCTAssertEqual(obscure.takeBatch(size: 1, excludingQueued: []), ["deep"])

        var standard = makeSession(tracks)
        XCTAssertEqual(standard.takeBatch(size: 1, excludingQueued: []), ["hit"])
    }

    func testModeChangeRebuildsOnlyUnissuedCandidates() {
        let tracks = [
            track("hit", artist: "a", genre: "rock", popularity: 0.95),
            track("deep", artist: "b", genre: "rock", popularity: 0.02),
        ]
        var session = makeSession(tracks)
        let issuedBefore = session.issuedTrackIds
        session.applyMode(.moreObscure, library: library(tracks + [track("seed", artist: "a")]))
        XCTAssertEqual(session.issuedTrackIds, issuedBefore)
        XCTAssertEqual(session.candidatePool.first?.stableId, "deep")
    }

    // MARK: - 确定性 / 编解码

    func testSameSeedProducesSameBatch() {
        var tracks: [RadioTrack] = []
        for index in 0 ..< 50 {
            tracks.append(track("t\(index)", artist: "artist\(index % 7)", genre: "g\(index % 3)", popularity: Double(index % 10) / 10))
        }
        var first = makeSession(tracks, randomSeed: 99)
        var second = makeSession(tracks, randomSeed: 99)
        XCTAssertEqual(first.takeBatch(size: 25, excludingQueued: []), second.takeBatch(size: 25, excludingQueued: []))

        let third = makeSession(tracks, randomSeed: 100)
        XCTAssertNotEqual(
            first.candidatePool.map(\.stableId),
            third.candidatePool.map(\.stableId),
            "不同 seed 的候选池不应完全一致（抖动应当起作用）"
        )
    }

    func testCodableRoundTrip() throws {
        var tracks: [RadioTrack] = []
        for index in 0 ..< 20 {
            tracks.append(track("t\(index)", artist: "artist\(index % 4)"))
        }
        var session = makeSession(tracks)
        _ = session.takeBatch(size: 5, excludingQueued: [])
        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(RadioSession.self, from: data)
        XCTAssertEqual(decoded, session)
    }

    func testRefillBatchTakesTwentyUniqueAfterInitialBatch() {
        var tracks: [RadioTrack] = []
        for index in 0 ..< 120 {
            tracks.append(track("t\(index)", artist: "artist\(index % 15)", genre: "g\(index % 5)"))
        }
        var session = makeSession(tracks)
        let first = session.takeBatch(size: 29, excludingQueued: [])
        session.replenishIfNeeded(library: library(tracks))
        let next = session.takeBatch(size: 20, excludingQueued: [])
        XCTAssertEqual(first.count, 29)
        XCTAssertEqual(next.count, 20)
        XCTAssertTrue(Set(first).isDisjoint(with: Set(next)))
    }

    func testPolicyConstants() {
        XCTAssertEqual(RadioSessionPolicy.initialBatchSize, 30)
        XCTAssertEqual(RadioSessionPolicy.refillBatchSize, 20)
        XCTAssertEqual(RadioSessionPolicy.refillThreshold, 5)
        XCTAssertEqual(RadioSessionPolicy.maxSessionTracks, 200)
    }

    // MARK: - 恢复计划

    func testRestorePlanKeepsLiveTrackAndRestoresQueueAroundIt() {
        let snapshot = RadioQueueSnapshot(queueStableIds: ["x", "y", "z"], currentIndex: 1)
        let plan = RadioRestorePlan.make(snapshot: snapshot, currentTrackStableId: "radio")
        XCTAssertEqual(plan.queueStableIds, ["x", "y", "radio", "z"])
        XCTAssertEqual(plan.currentIndex, 2)
    }

    func testRestorePlanLocatesCurrentTrackInSnapshot() {
        let snapshot = RadioQueueSnapshot(queueStableIds: ["x", "y", "z"], currentIndex: 2)
        let plan = RadioRestorePlan.make(snapshot: snapshot, currentTrackStableId: "x")
        XCTAssertEqual(plan.queueStableIds, ["x", "y", "z"])
        XCTAssertEqual(plan.currentIndex, 0)
    }

    func testRestorePlanWithoutCurrentOrSnapshot() {
        let empty = RadioQueueSnapshot(queueStableIds: [], currentIndex: 0)
        XCTAssertEqual(
            RadioRestorePlan.make(snapshot: empty, currentTrackStableId: "only").queueStableIds,
            ["only"]
        )
        let snapshot = RadioQueueSnapshot(queueStableIds: ["x", "y"], currentIndex: 9)
        let plan = RadioRestorePlan.make(snapshot: snapshot, currentTrackStableId: nil)
        XCTAssertEqual(plan.currentIndex, 1, "越界下标必须夹到队列范围内")
    }

}
