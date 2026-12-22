//
//  PlayerEngine+WebDAVResolve.swift
//  TingFi
//
//  macOS 播放链路入口的 WebDAV 入园曲目解析包装（2026-12-22）：先确保本地缓存命中
//  （缺失则下载；失败走既有用户可见失败通道），再交给既有 performMacLoadTrack
//  复用本地解码路由（不改 PlaybackSourceRoute 判据）。
//
//  为什么不让 performMacLoadTrack 自己变长：该文件已满 600 行结构预算，包装放这里
//  不挤占预算（结构与直觉：解析是跨平台语义，放在共享 Services）。
//

#if os(macOS)
    import Foundation

    extension PlayerEngine {
        func performMacLoadTrackResolvingWebDAV(
            _ inputTrack: Track,
            preservePlaybackTime: Bool,
            generation: UInt64
        ) async -> Bool {
            let resolved = await WebDAVTrackLocator.resolveForPlayer(inputTrack)
            if resolved.cancelled { return false }
            if let failureKey = resolved.failureKey {
                playbackState = .stopped
                isLoadingTrack = false
                reportPlaybackFailure(WebDAVStrings.message(for: failureKey))
                return false
            }
            guard loadGeneration.canCommit(generation) else { return false }
            return await performMacLoadTrack(
                resolved.track,
                preservePlaybackTime: preservePlaybackTime,
                generation: generation
            )
        }
    }
#endif
