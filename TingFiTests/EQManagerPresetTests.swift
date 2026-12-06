//
//  EQManagerPresetTests.swift
//  TingFiTests
//
//  B1 覆盖率批次：EQManager + Presets 的 DB 预设 CRUD 与 GraphicEQ 导入导出。
//  只测「决策 + 落库」，不启动音频引擎：内存 GRDB（DatabaseManager(dbWriter:) +
//  createTables()）经 EQManager.init(databaseManager:) 注入；此时 EQManager 无
//  AVAudioUnitEQ / SFB EQ 节点，SFBAudioEngineManager.applySFBEQSettings 只记一条
//  警告日志即返回，不会碰真实数据库或音频设备。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

@MainActor
struct EQManagerPresetTests {
    // MARK: - Fixture

    @MainActor
    private final class Fixture {
        let queue: DatabaseQueue
        let database: DatabaseManager
        let manager: EQManager

        init() throws {
            // 与生产 DatabaseManager 同一配置：级联删除（eq_band → eq_preset）才是生产行为
            var configuration = Configuration()
            configuration.prepareDatabase { db in
                try db.execute(sql: "PRAGMA foreign_keys = ON")
            }
            queue = try DatabaseQueue(configuration: configuration)
            database = DatabaseManager(dbWriter: queue)
            try database.createTables()
            manager = EQManager(databaseManager: database)
        }
    }

    private func makeFixture() throws -> Fixture {
        // init 会按 UserDefaults 恢复内置预设；测试里清掉，避免宿主残留影响 isEnabled/currentPreset
        UserDefaults.standard.removeObject(forKey: EQManager.builtinPresetUserDefaultsKey)
        UserDefaults.standard.removeObject(forKey: EQManager.builtinCustomGainsUserDefaultsKey)
        return try Fixture()
    }

    private func storedBands(_ fixture: Fixture, _ preset: EQPreset) async throws -> [EQBand] {
        try await fixture.database.getBands(for: preset)
    }

    private func importPreset(
        _ fixture: Fixture,
        text: String,
        name: String
    ) async throws -> EQPreset {
        try await fixture.manager.importGraphicEQPreset(from: text, name: name)
    }

    /// 等 saveSettings 的 Task 把 activePresetId 落到内存库（最多 2s）。
    private func waitForActivePresetId(_ presetId: Int64?, in database: DatabaseManager) async throws {
        for _ in 0 ..< 200 {
            if try await database.getEQSettings()?.activePresetId == presetId {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("saveSettings 未在 2s 内写入 activePresetId=\(presetId.map(String.init) ?? "nil")")
    }

    // MARK: - createPreset

    @Test("createPreset：预设与 bands 都落库，bandIndex 连续；已存 15dB 增益不被 ±12 截断")
    func createPresetPersistsBands() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "低音 +15",
            frequencies: [60, 230, 910],
            gains: [15.0, -12.0, 3.5],
            bandwidths: [1.0, 2.0, 0.5]
        )

        #expect(preset.id != nil)
        #expect(preset.isBuiltIn == false)
        #expect(preset.isActive == false)
        #expect(preset.presetType == .imported)

        let bands = try await storedBands(fixture, preset)
        #expect(bands.map(\.bandIndex) == [0, 1, 2])
        #expect(bands.map(\.frequency) == [60, 230, 910])
        // 手动编辑器给 ±18dB，DB 里已有 >12dB 的值——不得被任何一层偷偷截到 ±12
        #expect(bands.map(\.gain) == [15.0, -12.0, 3.5])
        #expect(bands.map(\.bandwidth) == [1.0, 2.0, 0.5])
    }

    @Test("createPreset：bandwidth 被夹到 0.05…5.0（EQBandMath 口径），越界值不原样入库")
    func createPresetClampsBandwidth() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "带宽边界",
            frequencies: [100, 1000],
            gains: [0, 0],
            bandwidths: [0.001, 10.0]
        )

        let bands = try await storedBands(fixture, preset)
        #expect(bands.map(\.bandwidth) == [0.05, 5.0])
    }

    @Test("createPreset：空 bands 只建预设、不建 band，也不报错")
    func createPresetEmptyBands() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "空预设",
            frequencies: [],
            gains: [],
            bandwidths: []
        )

        #expect(preset.id != nil)
        let bands = try await storedBands(fixture, preset)
        #expect(bands.isEmpty)

        let allPresets = try await fixture.database.getAllEQPresets()
        #expect(allPresets.contains { $0.id == preset.id })
    }

    @Test("createPreset：同名第二次调用抛错且不覆盖已有预设（eq_preset.name UNIQUE）")
    func createPresetDuplicateNameThrows() async throws {
        let fixture = try makeFixture()
        let first = try await fixture.manager.createPreset(
            name: "重名",
            frequencies: [1000],
            gains: [1.0]
        )

        do {
            _ = try await fixture.manager.createPreset(
                name: "重名",
                frequencies: [2000],
                gains: [2.0]
            )
            Issue.record("同名预设不应创建成功")
        } catch {
            // 预期：唯一约束拒绝
        }

        let allPresets = try await fixture.database.getAllEQPresets()
        #expect(allPresets.count == 1)
        #expect(allPresets[0].id == first.id)
        let bands = try await storedBands(fixture, allPresets[0])
        #expect(bands.map(\.frequency) == [1000])
    }

    // MARK: - updatePresetBands / updatePresetGains

    @Test("updatePresetBands：整组替换（旧行删除、新行按序），并把 updatedAt 刷新")
    func updatePresetBandsReplacesAll() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "替换",
            frequencies: [60, 230, 910],
            gains: [1, 2, 3],
            bandwidths: [1, 1, 1]
        )

        // 传一份 updatedAt = 0 的旧快照：更新后必须被刷新，否则说明时间戳没写回
        var stale = preset
        stale.updatedAt = 0
        try await fixture.manager.updatePresetBands(
            stale,
            frequencies: [100, 200],
            gains: [1.5, -2.5],
            bandwidths: [0.8, 1.2]
        )

        let bands = try await storedBands(fixture, preset)
        #expect(bands.map(\.bandIndex) == [0, 1])
        #expect(bands.map(\.frequency) == [100, 200])
        #expect(bands.map(\.gain) == [1.5, -2.5])
        #expect(bands.map(\.bandwidth) == [0.8, 1.2])

        let refreshed = try await fixture.database.getEQPreset(id: preset.id!)
        #expect((refreshed?.updatedAt ?? 0) > 0)
    }

    @Test("updatePresetBands：三数组长度不齐时按最短截断，不越界也不伪造缺失带宽")
    func updatePresetBandsTruncatesToShortest() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "长度不齐",
            frequencies: [100],
            gains: [0],
            bandwidths: [1]
        )

        try await fixture.manager.updatePresetBands(
            preset,
            frequencies: [100, 200, 300],
            gains: [1, 2, 3],
            bandwidths: [1.0, 2.0]
        )

        let bands = try await storedBands(fixture, preset)
        #expect(bands.count == 2)
        #expect(bands.map(\.frequency) == [100, 200])
    }

    @Test("updatePresetGains：只改增益并把 bandwidth 归一为 1.0（不再沿用旧带宽）")
    func updatePresetGainsResetsBandwidth() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "增益",
            frequencies: [100, 200],
            gains: [0, 0],
            bandwidths: [2.5, 4.0]
        )

        try await fixture.manager.updatePresetGains(
            preset,
            frequencies: [100, 200],
            gains: [5.0, -5.0]
        )

        let bands = try await storedBands(fixture, preset)
        #expect(bands.map(\.gain) == [5.0, -5.0])
        #expect(bands.map(\.bandwidth) == [1.0, 1.0])
    }

    // MARK: - deletePreset

    @Test("deletePreset：预设删除后 bands 级联清空（不留孤儿行）")
    func deletePresetCascadesBands() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "待删",
            frequencies: [100, 200],
            gains: [1, 2]
        )
        let presetId = try #require(preset.id)

        try await fixture.manager.deletePreset(preset)

        let removed = try await fixture.database.getEQPreset(id: presetId)
        #expect(removed == nil)
        let bands = try await storedBands(fixture, preset)
        #expect(bands.isEmpty)
    }

    @Test("deletePreset：内置预设拒删（EQError.cannotDeleteBuiltInPreset），预设仍在")
    func deleteBuiltInPresetThrows() async throws {
        let fixture = try makeFixture()
        let builtIn = EQPreset(
            name: "内置",
            isBuiltIn: true,
            isActive: false,
            presetType: .imported,
            createdAt: 0,
            updatedAt: 0
        )
        let saved = try await fixture.database.saveEQPreset(builtIn)

        do {
            try await fixture.manager.deletePreset(saved)
            Issue.record("内置预设不应被删除")
        } catch let error as EQError {
            guard case .cannotDeleteBuiltInPreset = error else {
                Issue.record("错误类型不符：\(error)")
                return
            }
        } catch {
            Issue.record("意外错误：\(error)")
        }

        let stillThere = try await fixture.database.getEQPreset(id: saved.id!)
        #expect(stillThere?.name == "内置")
    }

    @Test("deletePreset：删除当前选中预设时清掉 currentPreset（不留悬空 id）")
    func deleteCurrentPresetClearsSelection() async throws {
        let fixture = try makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "当前",
            frequencies: [1000],
            gains: [0]
        )
        fixture.manager.currentPreset = preset
        #expect(fixture.manager.currentPreset?.id == preset.id)
        // saveSettings 也是 Task；等它把 active_preset_id 落库再删，
        // 否则删除后落盘会撞 FK（只是后台日志噪音，但没必要留着）
        try await waitForActivePresetId(preset.id, in: fixture.database)

        try await fixture.manager.deletePreset(preset)

        #expect(fixture.manager.currentPreset == nil)
    }

    // MARK: - importGraphicEQPreset

    @Test("importGraphicEQPreset：合法 10 段文本 → imported 预设 + 10 个 band")
    func importValidTenBandText() async throws {
        let fixture = try makeFixture()
        let preset = try await importPreset(
            fixture,
            text: Self.tenBandText,
            name: "十段"
        )

        #expect(preset.presetType == .imported)
        #expect(preset.isBuiltIn == false)
        let bands = try await storedBands(fixture, preset)
        #expect(bands.count == 10)
        #expect(bands.map(\.frequency) == [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        #expect(bands.map(\.gain) == Array(repeating: 0.0, count: 10))
    }

    @Test("importGraphicEQPreset：9 段文本原样导入 9 段（不补 10 段、不擅改数据）")
    func importKeepsNonTenBandCount() async throws {
        let fixture = try makeFixture()
        let preset = try await importPreset(
            fixture,
            text: "GraphicEQ: 31 0; 62 0; 125 0; 250 0; 500 0; 1000 0; 2000 0; 4000 0; 8000 0",
            name: "九段"
        )

        let bands = try await storedBands(fixture, preset)
        #expect(bands.count == 9)
        #expect(bands.last?.frequency == 8000)
    }

    @Test("importGraphicEQPreset：脏行/非数字对跳过，合法对保留")
    func importSkipsDirtyLines() async throws {
        let fixture = try makeFixture()
        let preset = try await importPreset(
            fixture,
            text: """
            # 注释行
            GraphicEQ: 31 0; garbage; 62 abc; 125 1.5 extra; 250 -2
            """,
            name: "脏行"
        )

        let bands = try await storedBands(fixture, preset)
        #expect(bands.map(\.frequency) == [31, 125, 250])
        #expect(bands.map(\.gain) == [0, 1.5, -2])
        #expect(bands.map(\.bandIndex) == [0, 1, 2])
    }

    @Test("importGraphicEQPreset：空文本 / 无 GraphicEQ 行 / 空数据一律抛 invalidGraphicEQFormat 且不建预设")
    func importRejectsEmptyOrMalformedText() async throws {
        let fixture = try makeFixture()

        for text in ["", "hello", "GraphicEQ:"] {
            do {
                _ = try await importPreset(fixture, text: text, name: "非法")
                Issue.record("「\(text)」不应导入成功")
            } catch let error as EQError {
                guard case .invalidGraphicEQFormat = error else {
                    Issue.record("错误类型不符（\(text)）：\(error)")
                    continue
                }
            } catch {
                Issue.record("意外错误（\(text)）：\(error)")
            }
        }

        let allPresets = try await fixture.database.getAllEQPresets()
        #expect(allPresets.isEmpty)
    }

    @Test("exportPreset：导入 → 导出 → 再导入，频率/增益往返一致")
    func exportRoundTripMatchesImport() async throws {
        let fixture = try makeFixture()
        let first = try await importPreset(
            fixture,
            text: "GraphicEQ: 31 0; 62 -3.5; 125 1.5; 250 2",
            name: "往返1"
        )

        let exported = try await fixture.manager.exportPreset(first)
        #expect(exported == "GraphicEQ: 31 0.0; 62 -3.5; 125 1.5; 250 2.0")

        let second = try await importPreset(fixture, text: exported, name: "往返2")
        let firstBands = try await storedBands(fixture, first)
        let secondBands = try await storedBands(fixture, second)
        #expect(firstBands.map(\.frequency) == secondBands.map(\.frequency))
        #expect(firstBands.map(\.gain) == secondBands.map(\.gain))
    }

    // MARK: - defaultParametricFrequencies

    @Test("defaultParametricFrequencies 各 bandCount 与 EQBandMath 完全一致（单一事实源，不另写一份）")
    func defaultParametricFrequenciesDelegatesToBandMath() {
        for bandCount in [-1, 0, 1, 2, 3, 7, 10, 16, 17, 32] {
            let fromManager = EQManager.defaultParametricFrequencies(for: bandCount)
            #expect(fromManager == EQBandMath.defaultFrequencies(for: bandCount))
            #expect(fromManager.count == min(max(0, bandCount), EQBandMath.maxBands))
        }
    }

    // MARK: - Constants

    private static let tenBandText = "GraphicEQ: 31 0; 62 0; 125 0; 250 0; 500 0; 1000 0; 2000 0; 4000 0; 8000 0; 16000 0"
}
