//
//  RecommendationV3EngineCoverageTests.swift
//  TingFiTests
//
//  RecommendationV3Engine 的**行为**覆盖（2026-12-07 补覆盖率，第二轮）：
//   1. 三通道召回（A 种子 / B 相似 / C 探索）在注入假源下的产出形状与上下文标注；
//   2. 降级链：网易云失败 → Last.fm（仅非 CJK）→ 通用在线搜索；
//   3. 相似艺人源链：网易云相似歌曲失败 → Last.fm → MusicBrainz 兜底；
//   4. 探索通道的过滤语义（语种 / 年代 / 种子艺人剔除）与榜单热度参照；
//   5. iTunes 元数据标准化 + 单轮预算接线、排除 / 保留键、count 边界；
//   6. 生产接线（configured）与默认 provider 链构造。
//
//  全部注入假传输 / 假源：不发真实网络、不读真实设置、不碰 DB。
//

import Foundation
import Testing

@testable import TingFi

// MARK: - 夹具

/// 记录查询词的 actor（避免跨并发域可变捕获）。
private actor QueryLog {
    private var queries: [String] = []

    func record(_ query: String) {
        queries.append(query)
    }

    func all() -> [String] {
        queries
    }
}

/// 按 query 路由的在线搜索桩（记录调用顺序，受 limit 截断）。
private struct RoutedSearchProvider: OnlineSearchProviding {
    let source: RecommendationSource
    let log: QueryLog?
    let route: @Sendable (String) -> [RecommendationRemoteSong]

    init(
        source: RecommendationSource = .itunes,
        log: QueryLog? = nil,
        route: @escaping @Sendable (String) -> [RecommendationRemoteSong]
    ) {
        self.source = source
        self.log = log
        self.route = route
    }

    func search(query: String, limit: Int) async throws -> [RecommendationRemoteSong] {
        if let log { await log.record(query) }
        return Array(route(query).prefix(max(0, limit)))
    }
}

/// 字典驱动的相似艺人桩。
private struct DictionarySimilarSource: SimilarArtistProviding {
    var mapping: [String: [String]]
    var similarity: Double? = 0.88

    func similarArtists(to artist: String, limit: Int) async -> [LastFMArtist] {
        let names = Array((mapping[artist] ?? []).prefix(max(0, limit)))
        return names.map { LastFMArtist(name: $0, match: similarity) }
    }
}

/// 固定 API key（Last.fm 请求必须带 key）。
private struct FixedLastFMKey: LastFMKeyProviding {
    func apiKey() -> String? { "test-key" }
}

/// 榜单假传输：按店区返回预置 JSON。
private struct DictionaryChartTransport: AppleMusicChartTransporting {
    var twPayload: String?
    var usPayload: String?

    func data(from url: URL) async throws -> Data {
        let payload = url.absoluteString.contains("/tw/") ? twPayload : usPayload
        guard let payload else { throw AppleMusicChartError.invalidPayload }
        return Data(payload.utf8)
    }
}

private enum EngineFixture {
    static func song(
        _ title: String,
        _ artist: String,
        album: String? = nil,
        year: Int? = 2000,
        songID: Int? = nil,
        durationMs: Int? = 200_000,
        previewURL: URL? = nil,
        artworkURL: URL? = nil,
        source: RecommendationSource? = nil,
        popularity: Double? = nil
    ) -> RecommendationRemoteSong {
        RecommendationRemoteSong(
            title: title,
            artist: artist,
            album: album,
            year: year,
            songID: songID,
            durationMs: durationMs,
            previewURL: previewURL,
            artworkURL: artworkURL,
            source: source,
            popularity: popularity
        )
    }

    static func seed(_ artist: String, affinity: Double = 1) -> RecommendationSeedArtist {
        RecommendationSeedArtist(artist: artist, affinity: affinity, libraryCount: 5, playCount: 5, representativeTitles: [])
    }

    static func cluster(
        genre: String,
        decade: Int? = nil,
        language: RecommendationLanguage = .unknown,
        share: Double = 0.6
    ) -> RecommendationStyleCluster {
        RecommendationStyleCluster(genre: genre, decade: decade, language: language, share: share)
    }

    static func profile(
        seeds: [String],
        clusters: [RecommendationStyleCluster] = []
    ) -> RecommendationTasteProfileV3 {
        var profile = RecommendationTasteProfileV3()
        profile.seeds = seeds.map { seed($0) }
        profile.clusters = clusters
        return profile
    }

    /// 永远失败的传输（网易云客户端降级路径；立即返回，不触网）。
    static func failingTransport() -> MockNetworkTransport {
        MockNetworkTransport(
            dataHandler: { _ in throw URLError(.notConnectedToInternet) },
            redirectHandler: { _ in throw URLError(.notConnectedToInternet) },
            downloadHandler: { _, _ in throw URLError(.notConnectedToInternet) }
        )
    }

    static func lastFMClient(
        topTracks: [(title: String, artist: String)] = [],
        similar: [String] = []
    ) -> LastFMClient {
        let transport = MockNetworkTransport(
            dataHandler: { request in
                let url = request.url?.absoluteString ?? ""
                let json: String
                if url.contains("artist.getsimilar") {
                    let items = similar
                        .map { "{\"name\":\"\($0)\",\"match\":\"0.9\"}" }
                        .joined(separator: ",")
                    json = "{\"similarartists\":{\"artist\":[\(items)]}}"
                } else {
                    let items = topTracks
                        .map {
                            "{\"name\":\"\($0.title)\",\"artist\":{\"name\":\"\($0.artist)\"},\"duration\":\"200\"}"
                        }
                        .joined(separator: ",")
                    json = "{\"toptracks\":{\"track\":[\(items)]}}"
                }
                return (Data(json.utf8), MockNetworkTransport.httpResponse())
            },
            redirectHandler: { _ in (statusCode: 200, headers: [:], body: Data()) },
            downloadHandler: { _, _ in }
        )
        return LastFMClient(transport: transport, keyProvider: FixedLastFMKey(), timeout: 0.5)
    }

    static func chartClient(entries: [(id: String, title: String, artist: String)]) -> AppleMusicChartClient {
        let items = entries
            .map { "{\"id\":\"\($0.id)\",\"name\":\"\($0.title)\",\"artistName\":\"\($0.artist)\"}" }
            .joined(separator: ",")
        let payload = "{\"feed\":{\"results\":[\(items)]}}"
        return AppleMusicChartClient(
            transport: DictionaryChartTransport(twPayload: payload, usPayload: nil),
            cache: nil,
            ttl: 3600,
            clock: { Date() }
        )
    }
}

// MARK: - 入口 / 空画像

@Suite("推荐 v3 引擎：入口与空画像")
struct RecommendationV3EngineEntryTests {
    @Test("空画像 → 成功空结果，且一次源请求都不发")
    func emptyProfileReturnsEmptyWithoutRequests() async {
        let log = QueryLog()
        let provider = RoutedSearchProvider(log: log) { query in [EngineFixture.song(query, query)] }
        let engine = RecommendationV3Engine(providers: [provider])

        let result = await engine.recommend(profile: RecommendationTasteProfileV3(), count: 10)

        guard case .success(let items) = result else {
            Issue.record("空画像必须返回 success，实际 \(result)")
            return
        }
        #expect(items.isEmpty)
        let queries = await log.all()
        #expect(queries.isEmpty)
    }

    @Test("count <= 0 → 至少回 1 首（target = max(1, count)）")
    func nonPositiveCountStillReturnsOne() async {
        let provider = RoutedSearchProvider { query in
            (0 ..< 3).map { index in
                EngineFixture.song("Song \(index) of \(query)", query, album: "Album \(index)", source: .itunes)
            }
        }
        let engine = RecommendationV3Engine(providers: [provider])

        let result = await engine.recommend(profile: EngineFixture.profile(seeds: ["Alpha"]), count: 0)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(items.count == 1)
    }
}

// MARK: - A 种子通道

@Suite("推荐 v3 引擎：A 种子通道")
struct RecommendationV3EngineSeedChannelTests {
    @Test("种子热歌 → 候选带 channel/seedArtist/语种/封面/试听，源字段透传")
    func seedChannelAnnotatesContext() async {
        let provider = RoutedSearchProvider { query in
            (0 ..< 3).map { index in
                EngineFixture.song(
                    "Seed Song \(index) for \(query)",
                    query,
                    album: "Album \(query)-\(index)",
                    year: 2001,
                    previewURL: URL(string: "https://example.test/preview.mp3"),
                    artworkURL: URL(string: "https://example.test/cover.jpg"),
                    source: .itunes
                )
            }
        }
        let engine = RecommendationV3Engine(providers: [provider])

        // 批内上限「同艺人 ≤2」：两个种子艺人最多出 4 首
        let result = await engine.recommend(profile: EngineFixture.profile(seeds: ["Alpha", "Beta"]), count: 4)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(items.count == 4)
        #expect(Set(items.map { $0.seedArtist ?? "" }) == ["Alpha", "Beta"])
        #expect(items.allSatisfy { $0.channel == .seed })
        #expect(items.allSatisfy { $0.seedArtist == "Alpha" || $0.seedArtist == "Beta" })
        #expect(items.allSatisfy { $0.source == .itunes })
        #expect(items.allSatisfy { $0.language == .latin })
        #expect(items.allSatisfy { $0.previewURL != nil && $0.artworkURL != nil })
        #expect(items.allSatisfy { !$0.reasons.isEmpty })
    }

    @Test("Last.fm 热歌只兜非 CJK 艺人；CJK 种子直接走通用在线搜索")
    func lastFMOnlyForNonCJKAritists() async {
        let log = QueryLog()
        let provider = RoutedSearchProvider(log: log) { query in
            [EngineFixture.song("Provider Song \(query)", query)]
        }
        let engine = RecommendationV3Engine(
            providers: [provider],
            lastFM: EngineFixture.lastFMClient(topTracks: [("LF One", "Taylor Swift"), ("LF Two", "Taylor Swift")])
        )

        let result = await engine.recommend(
            profile: EngineFixture.profile(seeds: ["Taylor Swift", "张学友"]),
            count: 4
        )

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        let titles = Set(items.map(\.title))
        #expect(titles.contains("LF One"))
        #expect(titles.contains("LF Two"))
        #expect(titles.contains("Provider Song 张学友"))

        let queries = await log.all()
        #expect(queries.contains("张学友"), "CJK 艺人不该占用 Last.fm，应直接落到在线搜索")
        #expect(!queries.contains("Taylor Swift"), "Last.fm 已有热歌时不该再打通用搜索")
    }

    @Test("网易云客户端不可用 → 静默降级到通用在线搜索（不中断其它通道）")
    func neteaseFailureFallsBackToSearch() async {
        let provider = RoutedSearchProvider { query in
            [EngineFixture.song("Fallback \(query)", query, source: .netease)]
        }
        let engine = RecommendationV3Engine(
            providers: [provider],
            netease: NeteaseOnlineClient(transport: EngineFixture.failingTransport())
        )

        let result = await engine.recommend(profile: EngineFixture.profile(seeds: ["Alpha"]), count: 2)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(items.contains { $0.title == "Fallback Alpha" })
    }
}

// MARK: - B 相似通道

@Suite("推荐 v3 引擎：B 相似通道")
struct RecommendationV3EngineSimilarChannelTests {
    @Test("相似艺人热歌 → channel=similar 且 seedArtist = 被相似的种子；同艺人被剔除")
    func similarChannelSkipsSeedItself() async {
        let provider = RoutedSearchProvider { query in
            guard query == "Similar One" else { return [] }
            return (1 ... 2).map { index in
                EngineFixture.song("Sim \(index)", "Similar One", album: "Sim Album \(index)")
            }
        }
        let engine = RecommendationV3Engine(
            providers: [provider],
            similarArtistSource: DictionarySimilarSource(mapping: ["Seed A": ["Seed A", "Similar One"]])
        )

        let result = await engine.recommend(profile: EngineFixture.profile(seeds: ["Seed A"]), count: 4)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(Set(items.map(\.title)) == ["Sim 1", "Sim 2"])
        #expect(items.allSatisfy { $0.channel == .similar })
        #expect(items.allSatisfy { $0.seedArtist == "Seed A" })
    }

    @Test("相似源链：网易云失败 → Last.fm；Last.fm 也空 → MusicBrainz 兜底")
    func similarSourceFallsBackThroughChain() async {
        let neteaseDown = NeteaseOnlineClient(transport: EngineFixture.failingTransport())

        let lastFMHasData = NeteaseSimilarArtistSource(
            netease: neteaseDown,
            lastFM: EngineFixture.lastFMClient(similar: ["LF Related"]),
            fallback: nil
        )
        let first = await lastFMHasData.similarArtists(to: "Seed X", limit: 3)
        #expect(first.map(\.name) == ["LF Related"])

        let lastFMEmpty = NeteaseSimilarArtistSource(
            netease: neteaseDown,
            lastFM: EngineFixture.lastFMClient(similar: []),
            fallback: DictionarySimilarSource(mapping: ["Seed X": ["MB Related"]])
        )
        let second = await lastFMEmpty.similarArtists(to: "Seed X", limit: 3)
        #expect(second.map(\.name) == ["MB Related"])

        let allEmpty = NeteaseSimilarArtistSource(netease: neteaseDown, lastFM: nil, fallback: nil)
        let third = await allEmpty.similarArtists(to: "Seed X", limit: 3)
        #expect(third.isEmpty)
    }
}

// MARK: - C 探索通道

@Suite("推荐 v3 引擎：C 探索通道")
struct RecommendationV3EngineExploreChannelTests {
    @Test("探索过滤：跨语种 / 年代不符 / 种子艺人本人都被剔除，只留同簇新艺人")
    func exploreChannelFilters() async {
        let provider = RoutedSearchProvider { query in
            guard query == "city pop" else { return [] }
            return [
                EngineFixture.song("Explore Hit", "New Artist", year: 1985, songID: 101),
                EngineFixture.song("Wrong Decade", "Other Artist", year: 1995),
                EngineFixture.song("Seed Again", "Seed A", year: 1985),
                EngineFixture.song("First Love", "宇多田ヒカル", year: 1985),
            ]
        }
        let engine = RecommendationV3Engine(
            providers: [provider],
            chartClient: EngineFixture.chartClient(entries: [(id: "101", title: "Explore Hit", artist: "New Artist")])
        )
        let profile = EngineFixture.profile(
            seeds: ["Seed A"],
            clusters: [EngineFixture.cluster(genre: "city pop", decade: 1980, language: .latin)]
        )

        let result = await engine.recommend(profile: profile, count: 3)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(items.map(\.title) == ["Explore Hit"])
        let hit = items[0]
        #expect(hit.channel == .explore)
        #expect(hit.genre == "city pop")
        #expect(hit.seedArtist == nil)
        #expect(hit.language == .latin)
    }

    @Test("无榜单 / 簇无年代无语言 → 不因未知信号误杀候选")
    func exploreChannelWithoutChartOrClusterSignals() async {
        let provider = RoutedSearchProvider { query in
            guard query == "ambient" else { return [] }
            return [EngineFixture.song("Unknown Year", "Mystery Artist", year: nil)]
        }
        let engine = RecommendationV3Engine(providers: [provider])
        let profile = EngineFixture.profile(
            seeds: ["Seed A"],
            clusters: [EngineFixture.cluster(genre: "ambient", decade: nil, language: .unknown, share: 0.3)]
        )

        let result = await engine.recommend(profile: profile, count: 2)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(items.map(\.title) == ["Unknown Year"])
        #expect(items[0].channel == .explore)
    }
}

// MARK: - 标准化 / 预算 / 排除键

@Suite("推荐 v3 引擎：标准化与键过滤")
struct RecommendationV3EngineNormalizationTests {
    @Test("iTunes 标准化把脏曲名纠正成标准曲名并补年份；单轮预算 beginRun 生效")
    func normalizerCorrectsTitles() async {
        let normalizerProvider = RoutedSearchProvider { query in
            guard query.contains("Dirty") else { return [] }
            return [EngineFixture.song("她来听我的演唱会", "张学友", album: "走过1999", year: 1999)]
        }
        let normalizer = RecommendationMetadataNormalizer(
            provider: normalizerProvider,
            cache: RecommendationMetadataCache(),
            maxLookups: 5
        )
        let provider = RoutedSearchProvider { query in
            [EngineFixture.song("Dirty Title", query, year: nil)]
        }
        let budget = RecommendationRunBudget(maxITunesCalls: 5)
        let engine = RecommendationV3Engine(
            providers: [provider],
            metadataNormalizer: normalizer,
            itunesBudget: budget
        )

        let result = await engine.recommend(profile: EngineFixture.profile(seeds: ["张学友"]), count: 2)

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        #expect(items.contains { $0.title == "她来听我的演唱会" && $0.year == 1999 })
        let remaining = await budget.iTunesCallsRemaining
        #expect(remaining == 5, "本轮未消耗 iTunes 调用，预算应保持重置后的满额")
    }

    @Test("excludedTrackKeys 硬排除；keepKeys 让已下载曲目在本批不被排除")
    func excludedAndKeepKeys() async {
        let provider = RoutedSearchProvider { query in
            (1 ... 3).map { index in
                EngineFixture.song("Track \(index)", query, album: "Album \(index)")
            }
        }
        let engine = RecommendationV3Engine(providers: [provider])
        let excluded = RecommendationLibraryMatcher.key(title: "Track 1", artist: "Alpha")
        let kept = RecommendationLibraryMatcher.key(title: "Track 2", artist: "Alpha")
        var profile = EngineFixture.profile(seeds: ["Alpha"])
        profile.libraryKeys = [kept]

        let result = await engine.recommend(
            profile: profile,
            count: 3,
            excludedTrackKeys: [excluded],
            keepKeys: [kept]
        )

        guard case .success(let items) = result else {
            Issue.record("期望 success，实际 \(result)")
            return
        }
        let titles = Set(items.map(\.title))
        #expect(!titles.contains("Track 1"))
        #expect(titles.contains("Track 2"))
    }
}

// MARK: - 生产接线

@Suite("推荐 v3 引擎：生产接线")
struct RecommendationV3EngineWiringTests {
    @Test("默认 init 构造既有降级链；configured 接线网易云 / 相似源 / 榜单")
    func defaultAndConfiguredWiring() {
        let fallbackEngine = RecommendationV3Engine()
        #expect(fallbackEngine.providers.count == 1)
        #expect(fallbackEngine.netease == nil)

        let configured = RecommendationV3Engine.configured(DeleteSettings())
        #expect(!configured.providers.isEmpty)
        #expect(configured.netease != nil)
        #expect(configured.similarArtistSource != nil)
        #expect(configured.chartClient != nil)
    }
}
