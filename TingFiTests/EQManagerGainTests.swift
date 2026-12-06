//
//  EQManagerGainTests.swift
//  TingFiTests
//
//  B1 覆盖率批次：EQManager 的增益合成（用户预放大 + ReplayGain）、下发观察缝
//  eqSink、同预设重选的下发次数。用内存 GRDB 注入，不启动音频引擎。
//

import Foundation
import GRDB
import Testing

@testable import TingFi

@MainActor
struct EQManagerGainTests {
    // MARK: - Fixture

    @MainActor
    private final class Fixture {
        let queue: DatabaseQueue
        let database: DatabaseManager
        let manager: EQManager

        init() throws {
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

    /// 记录每一次下发，供「次数 + 参数」断言。
    @MainActor
    private final class FakeEQSink: EQLiveApplying {
        private(set) var updateCount = 0
        private(set) var globalGains: [Float] = []

        var lastGlobalGain: Float? { globalGains.last }

        func updateEQSettings() {
            updateCount += 1
        }

        func setGlobalGain(_ dB: Float) {
            globalGains.append(dB)
        }
    }

    private func makeFixture() async throws -> Fixture {
        UserDefaults.standard.removeObject(forKey: EQManager.builtinPresetUserDefaultsKey)
        UserDefaults.standard.removeObject(forKey: EQManager.builtinCustomGainsUserDefaultsKey)
        let fixture = try Fixture()
        // init 的 loadSettings() 是 Task；等它落出默认行（该分支只写库、不回写属性），
        // 之后再改状态就不会被初始化覆盖。
        await waitForDefaultSettings(fixture.database)
        return fixture
    }

    private func waitForDefaultSettings(_ database: DatabaseManager) async {
        for _ in 0 ..< 200 {
            if (try? await database.getEQSettings()) != nil {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("EQManager.loadSettings 未在 2s 内建出默认 settings 行")
    }

    private func waitUntil(_ what: String, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("等待超时：\(what)")
    }

    // MARK: - 增益合成

    @Test("EQ 关闭时 effectiveGlobalGainDB 只保留 ReplayGain 偏移（用户预放大归零）")
    func eqOffKeepsReplayGainOnly() async throws {
        let fixture = try await makeFixture()
        let sink = FakeEQSink()
        fixture.manager.eqSink = sink

        fixture.manager.globalGain = 6
        fixture.manager.replayGainOffset = 2

        #expect(fixture.manager.isEnabled == false)
        #expect(fixture.manager.effectiveGlobalGainDB == 2.0)
        // 关 EQ 后仍要下发 ReplayGain，否则等响度会随 EQ 开关一起消失（历史 bug）
        await waitUntil("关闭态下发 2dB") { sink.lastGlobalGain == 2.0 }
    }

    @Test("EQ 开启时 effectiveGlobalGainDB = 用户预放大 + ReplayGain，按和值下发")
    func eqOnAddsUserGainAndReplayGain() async throws {
        let fixture = try await makeFixture()
        let sink = FakeEQSink()
        fixture.manager.eqSink = sink

        fixture.manager.isEnabled = true
        fixture.manager.globalGain = 6
        fixture.manager.replayGainOffset = 2

        #expect(fixture.manager.effectiveGlobalGainDB == 8.0)
        await waitUntil("开启态下发 8dB") { sink.lastGlobalGain == 8.0 }
    }

    @Test("replayGainActive 阈值严格大于 0.001：恰好 1mdB 不算激活（SFB bypass 不能被误解除）")
    func replayGainActiveThreshold() async throws {
        let fixture = try await makeFixture()

        fixture.manager.replayGainOffset = 0.001
        #expect(fixture.manager.replayGainActive == false)

        fixture.manager.replayGainOffset = 0.0011
        #expect(fixture.manager.replayGainActive == true)

        fixture.manager.replayGainOffset = -0.0011
        #expect(fixture.manager.replayGainActive == true)
    }

    @Test("globalGain 变化 ≤0.01dB 不重复下发，>0.01dB 才下发（滑杆抖动不触发重配）")
    func globalGainChangeThreshold() async throws {
        let fixture = try await makeFixture()
        let sink = FakeEQSink()
        fixture.manager.eqSink = sink

        fixture.manager.globalGain = 5.0
        let afterFirst = sink.updateCount
        #expect(afterFirst == 1)

        fixture.manager.globalGain = 5.005
        #expect(sink.updateCount == afterFirst)

        fixture.manager.globalGain = 5.02
        #expect(sink.updateCount == afterFirst + 1)
    }

    @Test("DB 已存 15dB 增益加载后不被截到 ±12；手动编辑器按平台 ±18 夹紧")
    func storedGainAbove12PreservedEditorClampsAt18() async throws {
        let fixture = try await makeFixture()
        let preset = try await fixture.manager.createPreset(
            name: "15dB",
            frequencies: [1000],
            gains: [15.0]
        )

        let model = ManualEQEditorModel(gainRange: -18.0 ... 18.0)
        try await model.loadBands(for: preset, from: fixture.manager)

        #expect(model.bandGains == [15.0])

        model.setGain(30, at: 0)
        #expect(model.bandGains == [18.0])

        model.setGain(-30, at: 0)
        #expect(model.bandGains == [-18.0])
    }

    // MARK: - eqSink 下发

    @Test("选中 DB 预设：eqSink 收到一次 updateEQSettings + 一次 setGlobalGain(和值)")
    func presetSelectionNotifiesSink() async throws {
        let fixture = try await makeFixture()
        let sink = FakeEQSink()
        fixture.manager.eqSink = sink
        fixture.manager.isEnabled = true
        fixture.manager.globalGain = 3
        fixture.manager.replayGainOffset = 1.5

        let preset = try await fixture.manager.createPreset(
            name: "下发",
            frequencies: [100, 1000],
            gains: [2, -2]
        )
        let updatesBefore = sink.updateCount
        let gainsBefore = sink.globalGains.count

        fixture.manager.currentPreset = preset

        await waitUntil("预设应用一次") {
            sink.updateCount == updatesBefore + 1 && sink.globalGains.count == gainsBefore + 1
        }
        #expect(sink.lastGlobalGain == 4.5)
    }

    @Test("同 id 预设重选不重复下发；activatePreset 同 id 只补发一次（Q9-2 分支）")
    func samePresetReselectionDispatchesOnce() async throws {
        let fixture = try await makeFixture()
        let sink = FakeEQSink()
        fixture.manager.eqSink = sink
        fixture.manager.isEnabled = true

        let preset = try await fixture.manager.createPreset(
            name: "重选",
            frequencies: [100, 1000],
            gains: [1, -1]
        )
        // 开 EQ 本身已下发过一次（disabled 分支），先取基线再选预设
        let beforeSelection = sink.updateCount
        let gainsBeforeSelection = sink.globalGains.count
        fixture.manager.currentPreset = preset
        await waitUntil("首次应用完成") {
            sink.updateCount == beforeSelection + 1 && sink.globalGains.count == gainsBeforeSelection + 1
        }
        let baselineUpdates = sink.updateCount
        let baselineGains = sink.globalGains.count

        // 同 id 再赋值：didSet 的 id 比较应拦住，不能重复下发
        fixture.manager.currentPreset = preset
        #expect(sink.updateCount == baselineUpdates)
        #expect(sink.globalGains.count == baselineGains)

        // 内置预设切回同一 DB 预设的路径：currentPreset 不变，必须显式补发一次
        fixture.manager.activatePreset(preset)
        await waitUntil("activatePreset 补发一次") {
            sink.updateCount == baselineUpdates + 1 && sink.globalGains.count == baselineGains + 1
        }

        try? await Task.sleep(for: .milliseconds(150))
        // 只能一次：出现二次说明 didSet 与 activatePreset 双重下发
        #expect(sink.updateCount == baselineUpdates + 1)
        #expect(sink.globalGains.count == baselineGains + 1)
    }
}
