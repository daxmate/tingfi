//
//  LyricInterludePlanner.swift
//  TingFi
//
//  间奏感知插值的纯几何部分：把缺口内的 ASR token 切成「演唱簇」，
//  再把未命中行按字符权重投到簇并集上（跳过静音）。
//  只吃值、不碰对齐器状态；从 LyricAlignmentAligner 拆出（结构预算 600 行）。
//
// target: 双端共享（iOS + TingFiMac，见 pbxproj Mac 白名单）
//

import Foundation

enum LyricInterludePlanner {
    /// 间奏切分阈值（秒）：缺口内相邻 token 的静音 ≥ 它 → 视为两段演唱（中间是间奏）。
    /// 3.0s 取自真实歌曲：正常换气 / 停顿 < 2s，而有伴奏无人声的间奏通常 ≥ 4s；
    /// 阈值放在中间带，既不把换气切成碎簇，也不会把整段间奏并进演唱窗口。
    static let silenceGap: TimeInterval = 3.0

    /// 缺口边界（前锚结束 … 后锚开始）。
    struct GapBounds {
        let lower: TimeInterval
        let upper: TimeInterval
    }

    /// 缺口内的一段连续演唱（相邻 token 静音 < `silenceGap`）。
    struct SingingCluster {
        let start: TimeInterval
        let end: TimeInterval

        var duration: TimeInterval {
            max(end - start, 0)
        }
    }

    /// 缺口内的演唱簇：只取**完整落在缺口内**的 token（锚点行自身的 token 不会混进来），
    /// 相邻 token 的静音 ≥ `silenceGap` 就切簇。
    static func clusters(tokens: [AsrToken], bounds: GapBounds) -> [SingingCluster] {
        let inside = tokens
            .filter { $0.start >= bounds.lower && $0.end <= bounds.upper && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard var currentStart = inside.first?.start,
              var currentEnd = inside.first?.end
        else { return [] }
        var clusters: [SingingCluster] = []
        for token in inside.dropFirst() {
            if token.start - currentEnd >= silenceGap {
                clusters.append(SingingCluster(start: currentStart, end: currentEnd))
                currentStart = token.start
                currentEnd = token.end
            } else {
                currentEnd = max(currentEnd, token.end)
            }
        }
        clusters.append(SingingCluster(start: currentStart, end: currentEnd))
        return clusters
    }

    static func totalDuration(_ clusters: [SingingCluster]) -> TimeInterval {
        clusters.reduce(0) { $0 + $1.duration }
    }

    /// 按字符权重把行铺到簇并集上：簇首尾相接成压缩时间轴（静音不占长度），
    /// 行起点 / 终点映射回真实时间；跨簇的行在簇尾截断，不拖进静音。
    static func distribute(
        starts: inout [TimeInterval?],
        ends: inout [TimeInterval?],
        range: ClosedRange<Int>,
        weights: [Int],
        clusters: [SingingCluster]
    ) {
        let totalSpan = totalDuration(clusters)
        let totalWeight = weights.reduce(0, +)
        guard totalSpan > 0, totalWeight > 0 else { return }
        var virtualCursor: TimeInterval = 0
        for (offset, lineIndex) in range.enumerated() {
            let lineStart = position(at: virtualCursor, in: clusters)
            virtualCursor += totalSpan * Double(weights[offset]) / Double(totalWeight)
            let lineEnd = position(at: virtualCursor, in: clusters)
            starts[lineIndex] = lineStart.time
            if lineEnd.cluster == lineStart.cluster {
                ends[lineIndex] = max(lineEnd.time, lineStart.time)
            } else {
                ends[lineIndex] = clusters[lineStart.cluster].end
            }
        }
    }

    /// 压缩时间轴上的位置 → 真实时间 + 所属簇。
    private static func position(
        at virtual: TimeInterval,
        in clusters: [SingingCluster]
    ) -> (time: TimeInterval, cluster: Int) {
        var remaining = max(virtual, 0)
        for (clusterIndex, cluster) in clusters.enumerated() {
            if remaining <= cluster.duration || clusterIndex == clusters.count - 1 {
                return (cluster.start + min(remaining, cluster.duration), clusterIndex)
            }
            remaining -= cluster.duration
        }
        let last = clusters.count - 1
        return (clusters[last].end, last)
    }
}
