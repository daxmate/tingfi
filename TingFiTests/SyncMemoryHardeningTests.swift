//
//  SyncMemoryHardeningTests.swift
//  TingFiTests
//
//  2026-12-05 sync-mem 回归防线：
//  - 解码侧：超长 length 前缀必须**在收帧体之前**被拒（不得先把整块 append 进缓冲），
//    残缺帧的缓冲只到声明长度；协议错误 / 显式 release 后缓冲归零。
//  - 会话层：关闭（含帧解码失败触发的关闭）必须释放拼帧缓冲与密钥材料。
//  - 重试：指数退避 + 抖动的精确序列（可注入抖动 = 不依赖系统随机源）。
//
//  只做代码级验证（内存回环会话 + 纯函数），不启动模拟器、不做视觉自检。
//

import Foundation
import Testing
@testable import TingFi
#if canImport(Darwin)
    import Darwin
#endif

struct SyncMemoryHardeningTests {
    // MARK: - 工具

    /// 手工造帧头（10B）：magic + 大端 length + type + flags（不含帧体）。
    private static func header(
        type: SyncFrameType = .fileChunk,
        flags: UInt8 = 0,
        declaredLength: Int
    ) -> Data {
        var data = Data(SyncFrame.magic)
        data.append(UInt8((declaredLength >> 24) & 0xFF))
        data.append(UInt8((declaredLength >> 16) & 0xFF))
        data.append(UInt8((declaredLength >> 8) & 0xFF))
        data.append(UInt8(declaredLength & 0xFF))
        data.append(type.rawValue)
        data.append(flags)
        return data
    }

    // MARK: - 解码侧硬上限

    @Test("超长 length 前缀：帧头即拒绝，不把 8MB 帧体吞进缓冲")
    func oversizePrefixRejectedBeforePayload() {
        let huge = 0x7FFF_FFFF
        var bytes = Self.header(declaredLength: huge)
        bytes.append(Data(count: 8 * 1024 * 1024)) // 模拟对端猛灌帧体
        var decoder = SyncFrameDecoder()
        #expect(throws: SyncFrameError.payloadTooLarge(huge)) {
            _ = try decoder.feed(bytes)
        }
        // 协议错误 = 流已损坏：缓冲必须已释放（不残留帧头，更不残留帧体）
        #expect(decoder.bufferedCount == 0)
    }

    @Test("残缺帧：缓冲只到声明长度，不随喂入次数增长")
    func partialFrameStaysAtDeclaredLength() throws {
        let frame = SyncFrame(type: .fileChunk, payload: Data(repeating: 7, count: 1024))
        let bytes = try frame.encode()
        var decoder = SyncFrameDecoder()

        // 只给帧头 → 缓冲 10B，等帧体
        #expect(try decoder.feed(Data(bytes.prefix(SyncFrame.headerLength))).isEmpty)
        #expect(decoder.bufferedCount == SyncFrame.headerLength)

        // 先给 512B 帧体 → 缓冲 10 + 512
        let half = Data(bytes.dropFirst(SyncFrame.headerLength).prefix(512))
        #expect(try decoder.feed(half).isEmpty)
        #expect(decoder.bufferedCount == SyncFrame.headerLength + 512)

        // 补完 → 解出一帧、缓冲归零
        let rest = Data(bytes.dropFirst(SyncFrame.headerLength + 512))
        #expect(try decoder.feed(rest) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    @Test("声明长度内的尾块一次喂入仍只解一帧、缓冲归零")
    func exactFrameFeedLeavesNoResidue() throws {
        let frame = SyncFrame(type: .ping, payload: Data(count: 4096))
        let bytes = try frame.encode()
        var decoder = SyncFrameDecoder()
        #expect(try decoder.feed(bytes) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    @Test("release() 幂等：重复调用缓冲恒为 0，之后仍可正常收帧")
    func releaseClearsBufferIdempotently() throws {
        var decoder = SyncFrameDecoder()
        let frame = SyncFrame(type: .ping, payload: Data(count: 100))
        let bytes = try frame.encode()
        _ = try decoder.feed(Data(bytes.prefix(SyncFrame.headerLength + 10)))
        #expect(decoder.bufferedCount > 0)

        decoder.release()
        #expect(decoder.bufferedCount == 0)
        decoder.release()
        #expect(decoder.bufferedCount == 0)

        #expect(try decoder.feed(bytes) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    // MARK: - 容量回归守卫（2026-12-06 mem-guard）

    /// 拼帧缓冲的 capacity 只允许「一帧」级别，不随会话累计入站流量增长。
    ///
    /// 回归背景：旧实现用 `buffer.removeFirst()` 消费帧，头部空间永不回收；
    /// 后续 append 不断向后扩容 → 真机会话里出现 200MB / 70MB 的 `__DataStorage` 块。
    /// 修复改为 `removeAll(keepingCapacity: true)`；本测试守住这个**性质**：
    /// 喂满 300 帧（300MiB）后容量仍停在单帧上界附近，与累计字节无关。
    @Test("缓冲容量不随累计入站流量增长（拼帧不得线性膨胀）")
    func bufferedCapacityDoesNotGrowWithTraffic() throws {
        let payloadSize = 1 << 20 // 1MiB
        let frame = SyncFrame(type: .fileChunk, payload: Data(repeating: 0x5A, count: payloadSize))
        let frameBytes = try frame.encode()
        let frameLength = frameBytes.count
        // 协议单帧硬上限（16MiB payload + 10B 帧头）+ 256KiB 扩容余量。
        let capacityUpperBound = SyncFrameDecoder.maxFrameSize + 256 * 1024

        var decoder = SyncFrameDecoder()
        var baselineCapacity = 0
        var baselineAddress = 0

        // 1) 小流量基线：10 帧。
        var storageAddresses = Set<Int>()
        for index in 1 ... 10 {
            // mutating 调用留在 #expect 之外：宏对表达式的包装可能临时持有 decoder 副本，
            // 让 Data 多一个引用，进而影响观察到的存储地址。
            let frames = try decoder.feed(frameBytes)
            #expect(frames == [frame])
            #expect(decoder.bufferedCount == 0)
            storageAddresses.insert(decoder.bufferedStorageAddress)
            if index == 1 { baselineAddress = decoder.bufferedStorageAddress }
            if index == 10 { baselineCapacity = decoder.bufferedCapacity }
        }
        // 基线必须真的持有过一整帧（否则容量/地址断言会退化成恒真）。
        #expect(baselineAddress != 0)
        #expect(baselineCapacity >= payloadSize)
        #expect(baselineCapacity <= capacityUpperBound)

        // 2) 大流量：继续喂到累计 300 帧（约 300MiB），每帧解完缓冲必须归零。
        let footprintBefore = Self.footprint()
        var peakCapacity = baselineCapacity
        for _ in 11 ... 300 {
            let frames = try decoder.feed(frameBytes)
            #expect(frames == [frame])
            #expect(decoder.bufferedCount == 0)
            peakCapacity = max(peakCapacity, decoder.bufferedCapacity)
            storageAddresses.insert(decoder.bufferedStorageAddress)
        }
        let footprintAfter = Self.footprint()

        // 3) 性质断言：容量不随累计字节线性增长。
        //    (a) 底层存储地址**只作诊断，不参与判定**（2026-12-07 口径修订）：
        //        「300 帧最多 2 个地址」测的是分配器行为——COW / malloc 抖动 / 运行时
        //        换块都合法，CI attempt 1 曾出现 3 个地址假红。真正的性质是容量不增长，
        //        见下面 (b)/(c)。
        print("[mem-guard] 300 帧底层存储地址数=\(storageAddresses.count)（诊断，不判定）")
        //    (b) 观测到的存储字节数与 10 帧基线差 ≤ 一帧长度。
        #expect(decoder.bufferedCapacity - baselineCapacity <= frameLength)
        //    数字只作上界：全程不得超过协议单帧上界 + 余量。
        #expect(peakCapacity <= capacityUpperBound)
        //    (c) 兜底：喂 300MiB 的常驻内存增量必须远小于流量本身（旧实现
        //        macOS Foundation 实测 +245MiB；iOS 运行时 +12MiB）。
        #expect(footprintBefore > 0)
        #expect(footprintAfter - footprintBefore < 64 * 1024 * 1024)

        // 4) 释放路径：release() 归还容量，之后仍能正常解码（不把 decoder 弄坏）。
        decoder.release()
        #expect(decoder.bufferedCount == 0)
        #expect(decoder.bufferedCapacity == 0)
        #expect(try decoder.feed(frameBytes) == [frame])
        #expect(decoder.bufferedCount == 0)
    }

    /// 进程当前驻留内存（phys_footprint，字节）。用于「缓冲不随流量增长」的兜底断言。
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebounded in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebounded, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    // MARK: - 会话层：失败即释放

    @Test("会话关闭 → 入站拼帧缓冲归零")
    func sessionReleasesDecoderOnClose() {
        let fixture = SessionFixture.pairedHandshake()
        // 声明 1MB 却只给 100B：残缺帧滞留在拼帧缓冲里
        var bytes = Self.header(declaredLength: 1 << 20)
        bytes.append(Data(count: 100))
        fixture.hostSession.handleInboundData(bytes)
        #expect(fixture.hostSession.inboundBufferedBytes == SyncFrame.headerLength + 100)

        fixture.hostSession.cancel()
        #expect(fixture.hostSession.inboundBufferedBytes == 0)
    }

    @Test("帧解码失败 → 会话关闭且缓冲归零（坏流不挂在会话上）")
    func sessionReleasesDecoderOnProtocolError() {
        let fixture = SessionFixture.pairedHandshake()
        var bytes = Self.header(declaredLength: 0x7FFF_FFFF)
        bytes.append(Data(count: 1024))
        fixture.hostSession.handleInboundData(bytes)

        #expect(fixture.hostSession.phaseValue == .closed)
        #expect(fixture.hostSession.inboundBufferedBytes == 0)
    }

    @Test("关闭后入站数据被忽略（缓冲不再增长）")
    func closedSessionIgnoresInboundData() {
        let fixture = SessionFixture.pairedHandshake()
        fixture.clientSession.cancel()
        var bytes = Self.header(declaredLength: 64)
        bytes.append(Data(count: 10))
        fixture.clientSession.handleInboundData(bytes)
        #expect(fixture.clientSession.inboundBufferedBytes == 0)
    }
}

// MARK: - 退避

struct SyncRetryBackoffTests {
    @Test("无抖动序列：1 / 2 / 4 / 8 / 16 / 32 / 60 / 60（封顶 60s）")
    func deterministicSequence() {
        let backoff = SyncRetryBackoff(jitterRatio: 0)
        let delays = (1 ... 8).map { backoff.delay(afterAttempt: $0, jitterUnit: 0.5) }
        #expect(delays == [1, 2, 4, 8, 16, 32, 60, 60])
    }

    @Test("抖动有界：±20%，且封顶不超过 60s")
    func jitterBounds() {
        let backoff = SyncRetryBackoff(jitterRatio: 0.2)
        let low = backoff.delay(afterAttempt: 1, jitterUnit: 0) ?? -1
        let high = backoff.delay(afterAttempt: 1, jitterUnit: 1) ?? -1
        #expect(abs(low - 0.8) < 1e-9)
        #expect(abs(high - 1.2) < 1e-9)
        #expect((backoff.delay(afterAttempt: 20, jitterUnit: 1) ?? 0) <= 60)
        #expect((backoff.delay(afterAttempt: 20, jitterUnit: 1) ?? 0) > 0)
    }

    @Test("非法 attempt → nil（调用方按次数用尽处理）")
    func invalidAttemptReturnsNil() {
        let backoff = SyncRetryBackoff.standard
        #expect(backoff.delay(afterAttempt: 0, jitterUnit: 0.5) == nil)
        #expect(backoff.delay(afterAttempt: -3, jitterUnit: 0.5) == nil)
    }

    @Test("编排的清单重发用的就是标准退避（1 / 2 / 4 / 8）")
    func coordinatorUsesStandardBackoff() {
        let backoff = SyncCollectionSyncCoordinator.manifestResendBackoff
        let seq = (1 ... 4).map { backoff.delay(afterAttempt: $0, jitterUnit: 0.5) }
        #expect(seq == [1, 2, 4, 8])
    }
}
