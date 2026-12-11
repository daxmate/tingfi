//
//  ArtworkAccentCenter.swift
//  TingFi
//
//  强调色「跟随当前曲目封面主色」的唯一状态源（T11，2026-12-11；iOS + macOS 共用）。
//
//  角色：把「开关 + 当前曲目 + 封面图」收敛成一个可观察的封面色，供两端唯一的
//  强调色注入点读取（iOS ContentView 的 appAccentColor / macOS AccentStore），
//  视图不再各自取图 / 各自算色。取值失败（无封面 / 灰白黑封面）→ accentColor = nil，
//  调用方回落到手动主题色（手动优先）。
//
//  刷新时机（三处，都是「一次」而不是逐帧）：
//    ① 切歌：PlayerEngine.currentTrackPublisher（非视图消费者的唯一观察入口）；
//    ② 设置变化：.tingfiSettingsDidChange（开关开 / 关、点选手动色都由它触发）；
//    ③ 封面被重写：.tingfiArtworkRefreshed（刮削 / 手换封面，同曲换图要重算）。
//  取色本身在后台 task 里做（降采样 ≤64×64 再统计），主线程不阻塞；同封面走 LRU，
//  切回上一首不会重算（缓存实现在 ArtworkAccentExtractor）。
//

import Combine
import Foundation
import Observation
import SwiftUI
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

@MainActor
@Observable
final class ArtworkAccentCenter {
    /// 全局唯一实例（组合根注入视图；视图层不得直连——棘轮 ViewSharedSingletonContractTests）。
    static let shared = ArtworkAccentCenter()

    /// 当前曲目封面的强调色。nil = 未开启跟随 / 无封面 / 主色不达标 → 调用方用手动主题色。
    private(set) var accentColor: Color?

    /// 已经处理过的曲目标识（同曲的设置变化不重复取图；力重算走 force）。
    @ObservationIgnored private var loadedTrackID: String?
    /// 竞态代数：切歌 / 取消时 +1，晚到的旧结果直接丢弃（对齐 ArtworkBlurCache 的身份校验思路）。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()

    private init() {
        PlayerEngine.shared.currentTrackPublisher
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .tingfiSettingsDidChange)
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .tingfiArtworkRefreshed)
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh(force: true) }
            }
            .store(in: &cancellables)

        // 延迟到下一轮主线程：实例可能在 SwiftUI body 求值期首次创建，
        // 同步 refresh 会在「视图更新中」改可观察状态（运行时告警）。
        Task { [weak self] in self?.refresh() }
    }

    // MARK: - 刷新

    /// 重读设置与当前曲目，必要时（切歌 / 强制）重算封面色。
    /// 关闭跟随、无在播曲目、封面取色不达标 → accentColor = nil（调用方回落手动色）。
    func refresh(force: Bool = false) {
        guard DeleteSettings.load().artworkAccentEnabled, let track = PlayerEngine.shared.currentTrack else {
            cancelPending(resetTrack: true)
            accentColor = nil
            return
        }
        // 同一首、且已经算过（含「不达标 = nil」的结果）→ 设置变化不重复取图。
        if !force, track.stableId == loadedTrackID { return }

        loadedTrackID = track.stableId
        generation += 1
        let generation = generation
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            // 降采样留在主线程（64×64，微秒级）；只把已 Sendable 的像素缓冲交给后台统计，
            // 不再需要为传 CGImage 增加 @unchecked Sendable 包装（并发注解棘轮只降不升）。
            guard let image = await ArtworkManager.shared.getArtwork(for: track),
                  let buffer = Self.pixelBuffer(from: image) else {
                self.finish(resolved: nil, generation: generation)
                return
            }
            let resolved = await Task.detached(priority: .utility) {
                ArtworkAccentExtractor.cachedAccent(for: buffer)
            }.value
            self.finish(resolved: resolved, generation: generation)
        }
    }

    // MARK: - 私有

    private func finish(resolved: ArtworkAccentColor?, generation: Int) {
        guard !Task.isCancelled, generation == self.generation else { return }
        accentColor = resolved.map { color in
            Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: 1)
        }
    }

    private func cancelPending(resetTrack: Bool) {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        if resetTrack { loadedTrackID = nil }
    }

    private static func pixelBuffer(from image: ArtworkImage) -> ArtworkAccentExtractor.PixelBuffer? {
        #if os(iOS)
            guard let cgImage = image.cgImage else { return nil }
        #else
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #endif
        return ArtworkAccentExtractor.downsample(cgImage)
    }
}
