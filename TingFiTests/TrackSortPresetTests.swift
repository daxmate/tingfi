//
//  TrackSortPresetTests.swift
//  TingFiTests
//
//  B18 自定义排序方案（TrackSortPreset / TrackSortPresetStore）纯逻辑测试：
//    - 编码 / 解码往返（id / 顺序 / 字段 / 筛选）
//    - 脏数据容错：未知字段、缺名、方向缺失、重复名、坏筛选、纯数组 legacy、垃圾 JSON
//    - 保存（同名覆盖保留 id）/ 改名（重名拒绝）/ 删除
//    - 应用方案后的排序 / 筛选结果与直接设置一致
//
import Foundation
import Testing

@testable import TingFi

struct TrackSortPresetTests {
    // MARK: - Helpers

    private func makeDefaults() -> (UserDefaults, String) {
        let name = "TrackSortPresetTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, name)
    }

    private func cleanUp(_ defaults: UserDefaults, _ name: String) {
        defaults.removePersistentDomain(forName: name)
    }

    private func makeTrack(
        _ stableId: String,
        title: String? = nil,
        path: String = "/tmp/track.mp3"
    ) -> Track {
        Track(
            id: nil,
            stableId: stableId,
            albumId: nil,
            artistId: nil,
            title: title ?? stableId,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: path,
            fileSize: nil,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false
        )
    }

    // MARK: - 编码 / 解码

    @Test func roundTripKeepsIdOrderSpecAndFilter() throws {
        let filter = try #require(TrackFilter(field: .format, value: .format("flac")))
        let presets = [
            TrackSortPreset(name: "按标题", spec: TrackSortSpec(field: .title, direction: .ascending), filter: nil),
            TrackSortPreset(name: "无损", spec: TrackSortSpec(field: .sampleRate, direction: .descending), filter: filter),
            TrackSortPreset(name: "手动", spec: TrackSortSpec(field: .manualOrder), filter: nil),
        ]

        let decoded = TrackSortPresetStore.decode(TrackSortPresetStore.encode(presets))

        #expect(decoded == presets)
        #expect(decoded.map(\.name) == ["按标题", "无损", "手动"])
        #expect(decoded[1].filter?.storageValue == "format:FLAC")
    }

    @Test func emptyEncodeDecodeIsEmpty() {
        #expect(TrackSortPresetStore.decode(TrackSortPresetStore.encode([])).isEmpty)
    }

    @Test func garbageJSONYieldsEmpty() {
        #expect(TrackSortPresetStore.decode(Data("not json".utf8)).isEmpty)
        #expect(TrackSortPresetStore.decode(Data()).isEmpty)
        #expect(TrackSortPresetStore.decode(Data("{\"version\":1}".utf8)).isEmpty)
    }

    @Test func bareArrayIsAcceptedAsLegacy() throws {
        let json = """
        [{"name":"旧方案","field":"artist","direction":"descending"}]
        """
        let decoded = TrackSortPresetStore.decode(Data(json.utf8))
        #expect(decoded.count == 1)
        #expect(decoded[0].name == "旧方案")
        #expect(decoded[0].spec == TrackSortSpec(field: .artist, direction: .descending))
    }

    @Test func dirtyItemsAreDroppedIndividually() throws {
        let json = """
        {
          "version": 1,
          "presets": [
            {"name":"好方案","field":"title","direction":"ascending"},
            {"name":"","field":"title","direction":"ascending"},
            {"name":"未知字段","field":"futureField","direction":"ascending"},
            {"name":"方向坏了","field":"title","direction":"sideways"},
            {"name":"缺方向","field":"title"},
            {"name":"手动","field":"manualOrder"},
            {"name":"好方案","field":"album","direction":"ascending"},
            "not a dict",
            {"name":"坏筛选","field":"year","direction":"descending","filter":"year:不是年代"}
          ]
        }
        """
        let decoded = TrackSortPresetStore.decode(Data(json.utf8))
        // 「好方案」重复（保留第一条）、坏筛选保留方案但降级为无筛选；未知 id 自动生成
        #expect(decoded.map(\.name) == ["好方案", "手动", "坏筛选"])
        #expect(decoded[0].spec == TrackSortSpec(field: .title, direction: .ascending))
        #expect(decoded[1].spec == TrackSortSpec(field: .manualOrder))
        #expect(decoded[2].filter == nil)
    }

    @Test func unknownIDFormatsFallBackToFreshID() {
        let json = """
        {"presets":[{"id":"not-a-uuid","name":"x","field":"title","direction":"ascending"}]}
        """
        let decoded = TrackSortPresetStore.decode(Data(json.utf8))
        #expect(decoded.count == 1)
    }

    // MARK: - 保存 / 改名 / 删除

    @Test func saveCurrentPersistsAndTrimsName() throws {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        let saved = TrackSortPresetStore.saveCurrent(
            name: "  我的排序  ",
            spec: TrackSortSpec(field: .title, direction: .descending),
            filter: nil,
            defaults: defaults
        )
        let preset = try #require(saved)
        #expect(preset.name == "我的排序")

        let loaded = TrackSortPresetStore.load(defaults: defaults)
        #expect(loaded == [preset])
    }

    @Test func saveCurrentRejectsEmptyName() {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        #expect(TrackSortPresetStore.saveCurrent(
            name: "   ",
            spec: TrackSortSpec(field: .title),
            filter: nil,
            defaults: defaults
        ) == nil)
        #expect(TrackSortPresetStore.load(defaults: defaults).isEmpty)
    }

    @Test func saveCurrentSameNameReplacesInPlaceAndKeepsID() throws {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        let first = try #require(TrackSortPresetStore.saveCurrent(
            name: "方案A",
            spec: TrackSortSpec(field: .title),
            filter: nil,
            defaults: defaults
        ))
        TrackSortPresetStore.saveCurrent(
            name: "方案B",
            spec: TrackSortSpec(field: .album),
            filter: nil,
            defaults: defaults
        )
        // 大小写/变形不敏感的同名覆盖
        let replaced = try #require(TrackSortPresetStore.saveCurrent(
            name: "方案a",
            spec: TrackSortSpec(field: .artist, direction: .descending),
            filter: nil,
            defaults: defaults
        ))

        let loaded = TrackSortPresetStore.load(defaults: defaults)
        #expect(loaded.count == 2)
        #expect(loaded[0].id == first.id)
        #expect(replaced.id == first.id)
        #expect(loaded.map(\.name) == ["方案a", "方案B"])
        #expect(loaded[0].spec == TrackSortSpec(field: .artist, direction: .descending))
    }

    @Test func renameUpdatesAndRejectsDuplicates() throws {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        let a = try #require(TrackSortPresetStore.saveCurrent(
            name: "A", spec: TrackSortSpec(field: .title), filter: nil, defaults: defaults
        ))
        TrackSortPresetStore.saveCurrent(
            name: "B", spec: TrackSortSpec(field: .album), filter: nil, defaults: defaults
        )

        #expect(TrackSortPresetStore.updateName(id: a.id, to: "A2", defaults: defaults))
        #expect(TrackSortPresetStore.load(defaults: defaults).first?.name == "A2")

        #expect(!TrackSortPresetStore.updateName(id: a.id, to: "b", defaults: defaults))
        #expect(!TrackSortPresetStore.updateName(id: a.id, to: "  ", defaults: defaults))
        #expect(!TrackSortPresetStore.updateName(id: UUID(), to: "X", defaults: defaults))

        let loaded = TrackSortPresetStore.load(defaults: defaults)
        #expect(loaded.map(\.name) == ["A2", "B"])
    }

    @Test func deleteRemovesOnlyTarget() throws {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        let a = try #require(TrackSortPresetStore.saveCurrent(
            name: "A", spec: TrackSortSpec(field: .title), filter: nil, defaults: defaults
        ))
        TrackSortPresetStore.saveCurrent(
            name: "B", spec: TrackSortSpec(field: .album), filter: nil, defaults: defaults
        )

        #expect(TrackSortPresetStore.delete(id: a.id, defaults: defaults))
        #expect(!TrackSortPresetStore.delete(id: a.id, defaults: defaults))
        #expect(TrackSortPresetStore.load(defaults: defaults).map(\.name) == ["B"])
    }

    @Test func loadToleratesCorruptStoredData() {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        defaults.set(Data("broken".utf8), forKey: TrackSortPresetStore.defaultKey)
        #expect(TrackSortPresetStore.load(defaults: defaults).isEmpty)
    }

    @Test func loadAcceptsStringEncodedJSON() {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }

        let json = """
        {"presets":[{"name":"字符串存储","field":"title","direction":"ascending"}]}
        """
        defaults.set(json, forKey: TrackSortPresetStore.defaultKey)
        #expect(TrackSortPresetStore.load(defaults: defaults).map(\.name) == ["字符串存储"])
    }

    // MARK: - 应用方案 = 直接设排序

    @Test func applyingPresetSortsSameAsDirectSpec() throws {
        let tracks = [
            makeTrack("1", title: "beta"),
            makeTrack("2", title: "alpha"),
            makeTrack("3", title: "Gamma"),
        ]
        let direct = TrackSortSpec(field: .title, direction: .ascending)
        let preset = TrackSortPreset(name: "字母", spec: direct, filter: nil)
        let presetSpec = try #require(preset.spec)

        #expect(TrackSorting.sorted(tracks, by: presetSpec).map(\.stableId)
            == TrackSorting.sorted(tracks, by: direct).map(\.stableId))
    }

    @Test func applyingPresetFiltersSameAsDirectFilter() throws {
        let filter = try #require(TrackFilter(field: .format, value: .format("flac")))
        let preset = TrackSortPreset(
            name: "FLAC",
            spec: TrackSortSpec(field: .title),
            filter: filter
        )
        let tracks = [
            makeTrack("a", path: "/tmp/a.flac"),
            makeTrack("b", path: "/tmp/b.mp3"),
            makeTrack("c", path: "/tmp/c.FLAC"),
        ]
        let context = TrackFilterContext()

        let viaPreset = TrackFiltering.filtered(tracks, filter: preset.filter, context: context)
        let direct = TrackFiltering.filtered(tracks, filter: filter, context: context)
        #expect(viaPreset.map(\.stableId) == direct.map(\.stableId))
        #expect(viaPreset.map(\.stableId) == ["a", "c"])
    }

    @Test func displayDetailMentionsFieldDirectionAndFilter() throws {
        let filter = try #require(TrackFilter(field: .format, value: .format("flac")))
        let preset = TrackSortPreset(
            name: "x",
            spec: TrackSortSpec(field: .title, direction: .descending),
            filter: filter
        )
        #expect(preset.displayDetail.contains("FLAC"))
        #expect(!preset.displayDetail.isEmpty)
    }

    @Test func presetStoresMultiSelectFilterSetAndReadsLegacyToken() throws {
        let (defaults, name) = makeDefaults()
        defer { cleanUp(defaults, name) }
        let key = "presets_filter_set"

        let flac = try #require(TrackFilter(field: .format, value: .format("FLAC")))
        let mp3 = try #require(TrackFilter(field: .format, value: .format("MP3")))
        let set = TrackFilterSet([flac, mp3])
        let saved = try #require(TrackSortPresetStore.saveCurrent(
            name: "多选",
            spec: TrackSortSpec(field: .title),
            filters: set,
            key: key,
            defaults: defaults
        ))
        #expect(saved.filterSet == set)
        #expect(saved.filter == nil) // 多值不降级成单值
        #expect(TrackSortPresetStore.load(key: key, defaults: defaults).first?.filterSet == set)

        // 旧方案存档（单值 token）无需迁移即可读成单元素集合。
        let legacy = TrackSortPreset(
            id: UUID(),
            name: "旧",
            fieldToken: "title",
            directionToken: "ascending",
            filterToken: "format:FLAC"
        )
        TrackSortPresetStore.save([legacy], key: key, defaults: defaults)
        let legacyLoaded = try #require(TrackSortPresetStore.load(key: key, defaults: defaults).first)
        #expect(legacyLoaded.filterSet?.filters.count == 1)
        #expect(legacyLoaded.filter?.storageValue == "format:FLAC")
    }
}
