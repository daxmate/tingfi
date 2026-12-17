//
//  SyncPlaybackRemoteArtworkTests.swift
//  TingFiTests
//
//  T14 iOS 侧遥控封面单测（2026-12-17）：封面保留修复只补了 macOS 单测
//  （TingFiMacTests/SyncPlaybackRemoteTests.swift），而 iOS 覆盖率报告来自 TingFiTests，
//  新增可执行行 0 命中导致 CI「Coverage gate」红。本文件把同等覆盖落到 iOS 测试目标：
//    ① SyncPlaybackState.preservingArtwork(from:) 全部分支；
//    ② RemotePlaybackController.handle(_:) 入站状态帧经 preservingArtwork 合并：
//       同曲后续推送无封面保留上一份，切歌清掉。
//
//  控制器说明：`handle(_ frame:)` 只更新本实例状态（UserDefaults 读、设备列表读库；
//  不建连接、不写钥匙串），测试直接构造 `RemotePlaybackController()` 投递纯数据帧。
//

import Foundation
import Testing
@testable import TingFi

@Suite("遥控状态封面合并（preservingArtwork）")
struct SyncPlaybackRemoteArtworkTests {
    private let artwork = Data([0xFF, 0xD8, 0xFF, 0xE0])

    private func makeState(stableID: String?, artwork: Data?) -> SyncPlaybackState {
        SyncPlaybackState(
            currentTrack: stableID.map {
                SyncPlaybackTrack(stableID: $0, title: "Track", duration: 100, artworkJPEG: artwork)
            },
            position: 1,
            isPlaying: true,
            volume: 0.5,
            queue: .empty,
            updatedAtMillis: 1
        )
    }

    @Test("同曲后续推送 artworkJPEG=nil 继承上一份封面")
    func sameTrackKeepsPreviousArtwork() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let incoming = makeState(stableID: "a", artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        #expect(merged.currentTrack?.artworkJPEG == artwork)
        #expect(merged.currentTrack?.stableID == "a")
    }

    @Test("切歌不继承上一曲封面")
    func differentTrackDoesNotInheritArtwork() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let incoming = makeState(stableID: "b", artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        #expect(merged.currentTrack?.artworkJPEG == nil)
        #expect(merged == incoming)
    }

    @Test("incoming 自带封面优先于上一份")
    func incomingArtworkTakesPriority() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let fresh = Data([0xFF, 0xD8, 0x00, 0x01])
        let incoming = makeState(stableID: "a", artwork: fresh)
        let merged = incoming.preservingArtwork(from: previous)
        #expect(merged.currentTrack?.artworkJPEG == fresh)
    }

    @Test("previous 为 nil 原样返回")
    func noPreviousStatePassesThrough() {
        let incoming = makeState(stableID: "a", artwork: artwork)
        let merged = incoming.preservingArtwork(from: nil)
        #expect(merged == incoming)
    }

    @Test("currentTrack 为空时保持清空")
    func clearedTrackStaysCleared() {
        let previous = makeState(stableID: "a", artwork: artwork)
        let incoming = makeState(stableID: nil, artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        #expect(merged.currentTrack == nil)
        #expect(merged == incoming)
    }

    @Test("同曲但上一份无封面时保持 nil")
    func sameTrackWithoutPreviousArtworkStaysNil() {
        let previous = makeState(stableID: "a", artwork: nil)
        let incoming = makeState(stableID: "a", artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        #expect(merged.currentTrack?.artworkJPEG == nil)
        #expect(merged == incoming)
    }

    @Test("previous 当前曲为空时不继承")
    func previousWithoutCurrentTrackDoesNotInherit() {
        let previous = makeState(stableID: nil, artwork: nil)
        let incoming = makeState(stableID: "a", artwork: nil)
        let merged = incoming.preservingArtwork(from: previous)
        #expect(merged.currentTrack?.artworkJPEG == nil)
        #expect(merged == incoming)
    }
}

@Suite("遥控控制器入站状态帧合并封面")
@MainActor
struct RemotePlaybackControllerArtworkTests {
    private let artwork = Data([0xFF, 0xD8, 0xFF, 0xE0])

    private func makeState(stableID: String?, artwork: Data?) -> SyncPlaybackState {
        SyncPlaybackState(
            currentTrack: stableID.map {
                SyncPlaybackTrack(stableID: $0, title: "Track", duration: 100, artworkJPEG: artwork)
            },
            position: 1,
            isPlaying: true,
            volume: 0.5,
            queue: .empty,
            updatedAtMillis: 1
        )
    }

    private func frame(_ state: SyncPlaybackState, revision: UInt64) throws -> SyncFrame {
        let payload = try SyncPlaybackStateEnvelope.state(state, revision: revision).encoded()
        return SyncFrame(type: .playbackState, payload: payload)
    }

    @Test("带封面 → 同曲无封面保留 → 切歌清掉")
    func inboundStateFramesPreserveThenClearArtwork() throws {
        let controller = RemotePlaybackController()

        controller.handle(try frame(makeState(stableID: "a", artwork: artwork), revision: 1))
        #expect(controller.snapshot?.currentTrack?.stableID == "a")
        #expect(controller.snapshot?.currentTrack?.artworkJPEG == artwork)

        controller.handle(try frame(makeState(stableID: "a", artwork: nil), revision: 2))
        #expect(controller.snapshot?.currentTrack?.stableID == "a")
        #expect(controller.snapshot?.currentTrack?.artworkJPEG == artwork)

        controller.handle(try frame(makeState(stableID: "b", artwork: nil), revision: 3))
        #expect(controller.snapshot?.currentTrack?.stableID == "b")
        #expect(controller.snapshot?.currentTrack?.artworkJPEG == nil)
    }

    @Test("旧 revision 被丢弃，不覆盖当前快照")
    func staleRevisionIsIgnored() throws {
        let controller = RemotePlaybackController()
        controller.handle(try frame(makeState(stableID: "a", artwork: artwork), revision: 5))
        controller.handle(try frame(makeState(stableID: "b", artwork: nil), revision: 4))
        #expect(controller.snapshot?.currentTrack?.stableID == "a")
        #expect(controller.snapshot?.currentTrack?.artworkJPEG == artwork)
    }
}
