//
//  ViewsCLogicTests.swift
//  TingFiTests
//
//  Views 片 C 的纯逻辑锁值测试（2026-12-06）：
//    1. `EQCurveScale`：对数 x 轴 / 线性 y 轴映射 + 三处 clamp（原先零测试）
//    2. `LyricsLineEmphasis`：歌词行强调级别（前景色 0.75/0.4/0.18 与整行 0.9/0.6/0.3/0.15）
//    3. 五处时长格式化的**现有**行为（本次只锁不统一，发现差异由 maintainer 决定）：
//       · TingFi/Views/Player/PlayerProgressViews.swift:102-107      formatTime(TimeInterval 秒)
//       · TingFi/Views/Library/SearchResultsViews+SongRow.swift:274-283 formatDuration(Int 毫秒)
//       · TingFi/Views/Artists/ArtistRowViews.swift:149-158          formatDuration(Int 毫秒)
//       · TingFi/Views/Albums/AlbumViews+TrackRow.swift:174-183      formatDuration(Int 毫秒)
//       · TingFi/Views/Stats/ListeningStatsView.swift:312-340        ListeningStatsFormat.shortDuration(Int64 毫秒)
//       前四处是 private，测试**就地复制那一行表达式**（不为测试改生产可见性）。
//

import CoreGraphics
import Foundation
import Testing

@testable import TingFi

// MARK: - C1 EQ 曲线换算

/// `EQCurveGraph.plotRect(in:)` 是 View 上的 @MainActor 静态方法，整组放在主 actor 上（消除跨 isolate 警告）。
@MainActor
struct EQCurveScaleTests {
    /// 20Hz – 20kHz、±12dB、绘图区 100×100（左上角 12,12）
    private let scale = EQCurveScale(minFrequency: 20, maxFrequency: 20_000, minGain: -12, maxGain: 12)
    private let rect = CGRect(x: 12, y: 12, width: 100, height: 100)

    @Test("端点映射：最低频/最大增益 → 绘图区左上；最高频/最小增益 → 右下")
    func corners() {
        let topLeft = scale.point(frequency: 20, gain: 12, plotRect: rect)
        #expect(abs(topLeft.x - 12) < 1e-9)
        #expect(abs(topLeft.y - 12) < 1e-9)

        let bottomRight = scale.point(frequency: 20_000, gain: -12, plotRect: rect)
        #expect(abs(bottomRight.x - 112) < 1e-9)
        #expect(abs(bottomRight.y - 112) < 1e-9)
    }

    @Test("x 轴按 log10 分布：几何中点 632.455Hz 落在绘图区正中")
    func logMidpoint() {
        let center = scale.point(frequency: (20.0 * 20_000.0).squareRoot(), gain: 0, plotRect: rect)
        #expect(abs(center.x - 62) < 1e-9)
        #expect(abs(center.y - 62) < 1e-9)
    }

    @Test("x 轴线性于 log10：200Hz 正好三分之一处（20 → 20k 跨 3 个数量级）")
    func logThird() {
        let x = scale.point(frequency: 200, gain: 0, plotRect: rect).x
        #expect(abs(x - (12 + 100.0 / 3.0)) < 1e-9)
    }

    @Test("频率 clamp：下界内 20 与界外 1/500 同点，上界 20k 与界外 40k 同点")
    func frequencyClamp() {
        let atMin = scale.point(frequency: 20, gain: 0, plotRect: rect)
        let belowMin = scale.point(frequency: 1, gain: 0, plotRect: rect)
        #expect(belowMin == atMin)

        let atMax = scale.point(frequency: 20_000, gain: 0, plotRect: rect)
        let aboveMax = scale.point(frequency: 40_000, gain: 0, plotRect: rect)
        #expect(aboveMax == atMax)
        #expect(abs(atMax.x - 112) < 1e-9)
    }

    @Test("增益 clamp：+13dB 与 +12dB 同点（顶边），-13dB 与 -12dB 同点（底边）")
    func gainClamp() {
        let atMax = scale.point(frequency: 1_000, gain: 12, plotRect: rect)
        let aboveMax = scale.point(frequency: 1_000, gain: 13, plotRect: rect)
        #expect(aboveMax == atMax)
        #expect(abs(atMax.y - 12) < 1e-9)

        let atMin = scale.point(frequency: 1_000, gain: -12, plotRect: rect)
        let belowMin = scale.point(frequency: 1_000, gain: -13, plotRect: rect)
        #expect(belowMin == atMin)
        #expect(abs(atMin.y - 112) < 1e-9)
    }

    @Test("反解频率：minX → 20Hz、maxX → 20kHz、中点 → 632.455Hz、越界夹到边界")
    func frequencyForX() {
        #expect(abs(scale.frequency(forX: 12, plotRect: rect) - 20) < 1e-9)
        #expect(abs(scale.frequency(forX: 112, plotRect: rect) - 20_000) < 1e-6)
        #expect(abs(scale.frequency(forX: 62, plotRect: rect) - (20.0 * 20_000.0).squareRoot()) < 1e-6)
        #expect(abs(scale.frequency(forX: -100, plotRect: rect) - 20) < 1e-9)
        #expect(abs(scale.frequency(forX: 500, plotRect: rect) - 20_000) < 1e-6)
    }

    @Test("反解增益：minY → +12dB、maxY → -12dB、中点 → 0dB、越界夹到边界")
    func gainForY() {
        #expect(abs(scale.gain(forY: 12, plotRect: rect) - 12) < 1e-9)
        #expect(abs(scale.gain(forY: 112, plotRect: rect) + 12) < 1e-9)
        #expect(abs(scale.gain(forY: 62, plotRect: rect)) < 1e-9)
        #expect(abs(scale.gain(forY: -100, plotRect: rect) - 12) < 1e-9)
        #expect(abs(scale.gain(forY: 500, plotRect: rect) + 12) < 1e-9)
    }

    @Test("绘图区：四周留 12pt，尺寸不足时宽高兜底为 1")
    func plotRect() {
        #expect(EQCurveGraph.plotRect(in: CGSize(width: 100, height: 200)) == CGRect(x: 12, y: 12, width: 76, height: 176))
        #expect(EQCurveGraph.plotRect(in: CGSize(width: 10, height: 10)) == CGRect(x: 12, y: 12, width: 1, height: 1))
        #expect(EQCurveGraph.plotRect(in: .zero) == CGRect(x: 12, y: 12, width: 1, height: 1))
    }
}

// MARK: - C2 歌词行强调级别

struct LyricsLineEmphasisTests {
    @Test("普通模式当前句：accent + 全亮，与距离无关")
    func activeLine() {
        for distance in [0, 1, 2, 3, 9, 99] {
            let style = LyricsLineEmphasis.evaluate(distance: distance, isActive: true, isReading: false, karaokeOn: false)
            #expect(style.role == .accent)
            #expect(style.opacity == 1.0)
            #expect(style.rowOpacity == 1.0)
        }
    }

    @Test("普通模式距离档位：颜色 0.75/0.4/0.18 与整行 0.9/0.6/0.3/0.15")
    func distanceTiers() {
        let one = LyricsLineEmphasis.evaluate(distance: 1, isActive: false, isReading: false, karaokeOn: false)
        #expect(one.role == .primary)
        #expect(one.opacity == 0.75)
        #expect(one.rowOpacity == 0.9)

        let two = LyricsLineEmphasis.evaluate(distance: 2, isActive: false, isReading: false, karaokeOn: false)
        #expect(two.opacity == 0.4)
        #expect(two.rowOpacity == 0.6)

        let three = LyricsLineEmphasis.evaluate(distance: 3, isActive: false, isReading: false, karaokeOn: false)
        #expect(three.opacity == 0.18)
        #expect(three.rowOpacity == 0.3)

        // 第 3 档起颜色不再变淡（0.18 封顶），整行还有最后一档 0.15
        for distance in [4, 20, 99] {
            let far = LyricsLineEmphasis.evaluate(distance: distance, isActive: false, isReading: false, karaokeOn: false)
            #expect(far.opacity == 0.18)
            #expect(far.rowOpacity == 0.15)
        }
    }

    @Test("距离 0 归入最近档（与 1 同档）")
    func zeroDistance() {
        let zero = LyricsLineEmphasis.evaluate(distance: 0, isActive: false, isReading: false, karaokeOn: false)
        #expect(zero.opacity == 0.75)
        #expect(zero.rowOpacity == 0.9)
    }

    @Test("阅读态：整页全亮不分级（非当前行 primary 1.0，任何距离）")
    func readingMode() {
        let active = LyricsLineEmphasis.evaluate(distance: 0, isActive: true, isReading: true, karaokeOn: false)
        #expect(active.role == .accent)
        #expect(active.opacity == 1.0)
        #expect(active.rowOpacity == 1.0)

        for distance in [1, 2, 3, 99] {
            let other = LyricsLineEmphasis.evaluate(distance: distance, isActive: false, isReading: true, karaokeOn: false)
            #expect(other.role == .primary)
            #expect(other.opacity == 1.0)
            #expect(other.rowOpacity == 1.0)
        }
    }

    @Test("跟唱模式：当前句 accent 全亮，其余 primary 0.8（颜色与整行同档）")
    func karaokeMode() {
        let active = LyricsLineEmphasis.evaluate(distance: 0, isActive: true, isReading: false, karaokeOn: true)
        #expect(active.role == .accent)
        #expect(active.opacity == 1.0)
        #expect(active.rowOpacity == 1.0)

        for distance in [1, 2, 3, 99] {
            let other = LyricsLineEmphasis.evaluate(distance: distance, isActive: false, isReading: false, karaokeOn: true)
            #expect(other.role == .primary)
            #expect(other.opacity == 0.8)
            #expect(other.rowOpacity == 0.8)
        }
    }

    @Test("优先级：跟唱 > 阅读态 > 距离（跟唱时 reading=true 也走 0.8 档）")
    func precedence() {
        let both = LyricsLineEmphasis.evaluate(distance: 99, isActive: false, isReading: true, karaokeOn: true)
        #expect(both.opacity == 0.8)
        #expect(both.rowOpacity == 0.8)
    }
}

// MARK: - C3 五处时长格式化（只锁现有行为，实现未改）

struct ViewsDurationFormatTests {
    /// 复制自 `TingFi/Views/Player/PlayerProgressViews.swift:102-107`（private func formatTime）
    private func playerProgressFormatTime(_ time: TimeInterval) -> String {
        let safeTime = time.isFinite ? max(0, time) : 0
        let minutes = Int(safeTime) / 60
        let seconds = Int(safeTime) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// 复制自 `TingFi/Views/Library/SearchResultsViews+SongRow.swift:274-283`（private func formatDuration）
    private func searchSongRowFormatDuration(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1000
        let minutes = seconds / 60
        let remainingSeconds = seconds % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }

    /// 复制自 `TingFi/Views/Artists/ArtistRowViews.swift:149-158`（private func formatDuration）
    private func artistRowFormatDuration(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1000
        let minutes = seconds / 60
        let remainingSeconds = seconds % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }

    /// 复制自 `TingFi/Views/Albums/AlbumViews+TrackRow.swift:174-183`（private func formatDuration）
    private func albumTrackRowFormatDuration(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1000
        let minutes = seconds / 60
        let remainingSeconds = seconds % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }

    @Test("播放页 formatTime（TimeInterval 秒）：m:ss、负数/NaN/∞ 归零、无小时分支")
    func playerProgress() {
        #expect(playerProgressFormatTime(0) == "0:00")
        #expect(playerProgressFormatTime(59) == "0:59")
        #expect(playerProgressFormatTime(59.9) == "0:59")
        #expect(playerProgressFormatTime(60) == "1:00")
        #expect(playerProgressFormatTime(3_599) == "59:59")
        #expect(playerProgressFormatTime(3_600) == "60:00")
        #expect(playerProgressFormatTime(3_661) == "61:01")
        #expect(playerProgressFormatTime(86_399) == "1439:59")
        #expect(playerProgressFormatTime(-1.5) == "0:00")
        #expect(playerProgressFormatTime(-3_600) == "0:00")
        #expect(playerProgressFormatTime(.infinity) == "0:00")
        #expect(playerProgressFormatTime(-.infinity) == "0:00")
        #expect(playerProgressFormatTime(.nan) == "0:00")
    }

    @Test("三处曲目行 formatDuration（Int 毫秒）：同一张表，三处逐条一致")
    func trackRows() {
        // (毫秒, 期望)：与播放页相同输入下的**现状**（含两处已知差异：负数不夹、无小时分支）
        let cases: [(Int, String)] = [
            (0, "0:00"),
            (-1, "0:00"),
            (1_000, "0:01"),
            (59_000, "0:59"),
            (59_999, "0:59"),
            (60_000, "1:00"),
            (3_599_000, "59:59"),
            (3_600_000, "60:00"),
            (3_661_000, "61:01"),
            (86_399_000, "1439:59"),
            (-1_500, "0:-1"),
            (-60_000, "-1:00"),
        ]
        for (milliseconds, expected) in cases {
            #expect(searchSongRowFormatDuration(milliseconds) == expected)
            #expect(artistRowFormatDuration(milliseconds) == expected)
            #expect(albumTrackRowFormatDuration(milliseconds) == expected)
        }
    }

    @Test("统计页 shortDuration（Int64 毫秒）：负数夹 0，≥1h 走 h:mm:ss")
    func listeningStats() {
        #expect(ListeningStatsFormat.shortDuration(0) == "0:00")
        #expect(ListeningStatsFormat.shortDuration(59_000) == "0:59")
        #expect(ListeningStatsFormat.shortDuration(60_000) == "1:00")
        #expect(ListeningStatsFormat.shortDuration(3_599_000) == "59:59")
        #expect(ListeningStatsFormat.shortDuration(3_600_000) == "1:00:00")
        #expect(ListeningStatsFormat.shortDuration(3_661_000) == "1:01:01")
        #expect(ListeningStatsFormat.shortDuration(7_261_000) == "2:01:01")
        #expect(ListeningStatsFormat.shortDuration(-1_500) == "0:00")
        #expect(ListeningStatsFormat.shortDuration(-3_600_000) == "0:00")
        #expect(ListeningStatsFormat.shortDuration(Int64.min) == "0:00")
    }
}
