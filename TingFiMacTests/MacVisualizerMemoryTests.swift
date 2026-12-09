//
//  MacVisualizerMemoryTests.swift
//  TingFiMacTests
//
//  频谱可见性门控 + 停止播放内存归还的纯逻辑测试。
//  随生产源码编入本 target：MacWindowVisibility.swift / MemoryReliefPolicy.swift
//  （本 target 不链接 App，习惯是直接编入被测源文件）。
//

import CoreGraphics
import XCTest

final class MacVisualizerMemoryTests: XCTestCase {
    // MARK: - 窗口可见性（MacWindowVisibilityRule）

    func testNoWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: false,
                isVisible: true,
                isMiniaturized: false,
                occlusionVisible: true
            ),
            "没有窗口（还未挂到 window / 已脱离）必须判不可见"
        )
    }

    func testMiniaturizedWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: true,
                isMiniaturized: true,
                occlusionVisible: true
            ),
            "最小化的窗口 isVisible 仍为 true，必须由 isMiniaturized 拦下"
        )
    }

    func testOccludedWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: true,
                isMiniaturized: false,
                occlusionVisible: false
            ),
            "被不透明窗口完全遮挡（occlusion 不含 .visible）必须停画"
        )
    }

    func testOrderedOutWindowIsNotVisible() {
        XCTAssertFalse(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: false,
                isMiniaturized: false,
                occlusionVisible: false
            ),
            "orderOut 后窗口不 visible，必须停画"
        )
    }

    func testVisibleUnoccludedWindowIsVisible() {
        XCTAssertTrue(
            MacWindowVisibilityRule.isVisible(
                hasWindow: true,
                isVisible: true,
                isMiniaturized: false,
                occlusionVisible: true
            ),
            "正常可见（未最小化、遮挡状态含 .visible）必须继续绘制"
        )
    }

    // MARK: - 内存归还策略（MemoryReliefPolicy）

    func testPlaybackStoppingRelievesMemory() {
        XCTAssertTrue(
            MemoryReliefPolicy.shouldRelieve(previous: .playing, current: .stopped),
            "播放 → 停止 必须归还"
        )
    }

    func testPausingDoesNotRelieveMemory() {
        XCTAssertFalse(
            MemoryReliefPolicy.shouldRelieve(previous: .playing, current: .paused),
            "暂停不是停止：不许在暂停瞬间清封面缓存"
        )
    }

    func testPlayingNeverRelievesMemory() {
        XCTAssertFalse(MemoryReliefPolicy.shouldRelieve(previous: .playing, current: .playing))
        XCTAssertFalse(MemoryReliefPolicy.shouldRelieve(previous: .paused, current: .playing))
        XCTAssertFalse(MemoryReliefPolicy.shouldRelieve(previous: .stopped, current: .playing))
    }

    func testUnknownPreviousPhaseDoesNotRelieveMemory() {
        XCTAssertFalse(
            MemoryReliefPolicy.shouldRelieve(previous: nil, current: .stopped),
            "前一态未知（刚启动 / 视图刚重建）不归还，避免启动即清缓存"
        )
    }

    func testRepeatedStopDoesNotRelieveMemory() {
        XCTAssertFalse(
            MemoryReliefPolicy.shouldRelieve(previous: .stopped, current: .stopped),
            "重复 stopped 不重复触发（幂等）"
        )
    }

    func testPausedThenStoppedRelievesMemory() {
        XCTAssertTrue(
            MemoryReliefPolicy.shouldRelieve(previous: .paused, current: .stopped),
            "暂停后真正停止仍要归还"
        )
    }

    // MARK: - 延迟归还（2026-12-09：切歌不得清掉正在显示的封面）

    func testReliefDelayOutlastsTrackSwitch() {
        XCTAssertGreaterThanOrEqual(
            MemoryReliefPolicy.stoppedReliefDelaySeconds, 3,
            "延迟必须明显长于一次切歌（playing→loading→stopped→playing 的过渡窗口）"
        )
    }

    func testDelayedReliefOnlyWhenStillStopped() {
        XCTAssertTrue(
            MemoryReliefPolicy.shouldPerformDelayedRelief(current: .stopped),
            "一直停在 stopped：到期归还"
        )
        for phase in [MemoryReliefPolicy.PlaybackPhase.playing, .paused, .loading] {
            XCTAssertFalse(
                MemoryReliefPolicy.shouldPerformDelayedRelief(current: phase),
                "离开 stopped（(phase)）= 只是切歌/继续播，到期也不许归还"
            )
        }
    }

    func testTrackSwitchSequenceNeverRelievesAtExpiry() {
        // 真机切歌链路：.playing → .loading → .stopped → .playing
        let sequence: [MemoryReliefPolicy.PlaybackPhase] = [.loading, .stopped, .playing]
        var previous: MemoryReliefPolicy.PlaybackPhase? = .playing
        var scheduled = 0
        for current in sequence {
            if MemoryReliefPolicy.shouldRelieve(previous: previous, current: current) {
                scheduled += 1
                // 过渡窗口结束前就离开 stopped ⇒ 延迟归还必须自取消。
                XCTAssertFalse(
                    MemoryReliefPolicy.shouldPerformDelayedRelief(current: .playing),
                    "切歌经过 stopped 后继续播放，不得归还（否则正在显示的封面被清空）"
                )
            }
            previous = current
        }
        XCTAssertEqual(scheduled, 1, "切歌只登记一次归还窗口，且必须被随后离开 stopped 取消")
    }

    // MARK: - 频谱条几何 / 不透明度（2026-12-07 NSView 自绘路径）

    /// 几何与透明度必须与旧 SwiftUI Canvas 路径逐项一致（换绘制层不改视觉）。
    func testBarsMatchLegacyGeometry() {
        let size = CGSize(width: 420, height: 44)
        let bars = MacSpectrumBarsGeometry.bars(levels: [0, 0.25, 0.5, 1], size: size)
        XCTAssertEqual(bars.count, 4)

        // 条宽 = (420 - 2·3) / 4
        let width: CGFloat = 103.5
        for (index, bar) in bars.enumerated() {
            XCTAssertEqual(bar.rect.width, width, "第 \(index) 条宽度应按间距均分")
            XCTAssertEqual(bar.rect.minX, CGFloat(index) * (width + 2), "第 \(index) 条横向步进 = 条宽 + 间距")
            XCTAssertEqual(bar.cornerRadius, width / 2, "圆角 = 条宽 / 2")
            // 底对齐：条底部贴着视图底边
            XCTAssertEqual(bar.rect.maxY, size.height, accuracy: 1e-9, "第 \(index) 条应底对齐")
        }

        // 条高 = max(2, level·height)
        XCTAssertEqual(bars[0].rect.height, 2, "level 0 仍保留 2pt 最小高度")
        XCTAssertEqual(bars[1].rect.height, 11, accuracy: 1e-9, "level 0.25 → 11pt")
        XCTAssertEqual(bars[2].rect.height, 22, accuracy: 1e-9, "level 0.5 → 22pt")
        XCTAssertEqual(bars[3].rect.height, 44, accuracy: 1e-9, "level 1 → 整高")
        XCTAssertEqual(bars[3].rect.minY, 0, accuracy: 1e-9)
    }

    /// 不透明度 = 0.35 + 0.65·min(1, level·1.4)。
    func testBarOpacityFormula() {
        XCTAssertEqual(MacSpectrumBarsGeometry.opacity(for: 0), 0.35, accuracy: 1e-9)
        XCTAssertEqual(MacSpectrumBarsGeometry.opacity(for: 0.25), 0.5775, accuracy: 1e-9)
        XCTAssertEqual(MacSpectrumBarsGeometry.opacity(for: 0.5), 0.805, accuracy: 1e-9)
        XCTAssertEqual(MacSpectrumBarsGeometry.opacity(for: 1), 1, accuracy: 1e-9)
        // min(1, …) 截断：更大的输入不再加不透明度
        XCTAssertEqual(MacSpectrumBarsGeometry.opacity(for: 1.4), 1, accuracy: 1e-9)
    }

    /// 条宽有 1pt 下限；空数据 / 零尺寸不画。
    func testBarWidthFloorAndEmptyInput() {
        // 32 条挤在 10pt 里：均分结果是负数 → 必须夹到 1pt
        XCTAssertEqual(MacSpectrumBarsGeometry.barWidth(count: 32, width: 10), 1)
        XCTAssertEqual(MacSpectrumBarsGeometry.barWidth(count: 0, width: 420), 0)

        XCTAssertTrue(MacSpectrumBarsGeometry.bars(levels: [], size: CGSize(width: 420, height: 44)).isEmpty)
        XCTAssertTrue(MacSpectrumBarsGeometry.bars(levels: [0.5], size: .zero).isEmpty)
        XCTAssertTrue(MacSpectrumBarsGeometry.bars(levels: [0.5], size: CGSize(width: 0, height: 44)).isEmpty)
    }

    /// apply 去重：同值不重绘；levels 或强调色变化才重绘。
    func testRedrawOnlyWhenInputChanges() {
        let state = MacSpectrumRedrawState(levels: [0.1, 0.2], accentComponents: [1, 0, 0, 1])
        XCTAssertTrue(
            MacSpectrumRedrawState.needsRedraw(from: nil, to: state),
            "首次应用必须重绘"
        )
        XCTAssertFalse(
            MacSpectrumRedrawState.needsRedraw(from: state, to: state),
            "同值（同帧重复写入）不重绘"
        )

        var levelsChanged = state
        levelsChanged.levels[1] = 0.3
        XCTAssertTrue(MacSpectrumRedrawState.needsRedraw(from: state, to: levelsChanged))

        var accentChanged = state
        accentChanged.accentComponents = [0, 0, 1, 1]
        XCTAssertTrue(MacSpectrumRedrawState.needsRedraw(from: state, to: accentChanged))
    }
}
