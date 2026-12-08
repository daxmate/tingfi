//
//  PlayerEngine+TimeABLoop.swift
//  TingFi
//
//  B19 时间 AB 循环的播放器门面（iOS + macOS 共享）：
//  设置 / 清除 / 开关 + 每 0.25s tick 的到点回跳。
//
//  分层：区间判定与状态机在 Models/TimeABLoop.swift（纯逻辑、单测全覆盖）；
//  本文件只做 seek 接线 —— 回跳走与进度条完全相同的 PlayerEngine.seek(to:)
//  路径（SFB / 解码 / native 各路由行为一致），因此 seek 语义天然与进度条一致。
//
//  平滑性：seek 前取消交叉淡化并恢复增益（seek(to:) 内既有行为），回跳点就是
//  用户设置的 A 点；不做额外音量斜坡（避免与 ReplayGain / 用户 EQ 叠加出错）。
//  播放器时间分辨率 0.25s，越过 B 点的最大提前量同为一个 tick（约 0.25s）。
//
import Foundation

extension PlayerEngine {
    // MARK: - 门面

    /// 设置时间 AB 循环（秒，区间 [start, end)）。非法参数返回 false 且不改动现状。
    @discardableResult
    func setTimeABLoop(start: TimeInterval, end: TimeInterval) -> Bool {
        let ok = timeABLoopCoordinator.setLoop(start: start, end: end, trackId: currentTrack?.stableId)
        if ok {
            AppLog.info(.general, "🔁 Time AB loop set: \(start)s - \(end)s")
        } else {
            AppLog.warn(.general, "⚠️ Invalid time AB loop ignored: \(start)s - \(end)s")
        }
        return ok
    }

    /// 清除区间（开关状态保持；再次设置时按新区间启用）。
    func clearTimeABLoop() {
        timeABLoopCoordinator.clear()
    }

    /// 循环开关：关 = 保留区间但不回跳；开 = 按原区间继续。
    func setTimeABLoopEnabled(_ enabled: Bool) {
        timeABLoopCoordinator.setEnabled(enabled)
    }

    var timeABLoop: TimeABLoop? { timeABLoopCoordinator.loop }
    var isTimeABLoopEnabled: Bool { timeABLoopCoordinator.isEnabled }
    /// 区间绑定的曲目（nil = 未绑定；切歌后旧区间不再生效）。
    var timeABLoopTrackId: String? { timeABLoopCoordinator.boundTrackId }

    // MARK: - Tick

    /// 播放 tick 调用：到 B 点回 A 点。
    ///
    /// 跟唱行号 AB 生效时让位（行号语义优先），但不修改本状态机 ——
    /// 退出跟唱 / 取消行号循环后时间循环自动恢复。
    func applyTimeABLoopIfNeeded() async {
        let karaoke = KaraokeController.shared
        let lineLoopActive = TimeABLoopCoexistence.karaokeLineLoopActive(
            isKaraokeOn: karaoke.isKaraokeOn,
            hasKaraokeABLoop: karaoke.abLoop != nil
        )
        guard let target = timeABLoopCoordinator.seekTargetIfNeeded(
            at: playbackTime,
            currentTrackId: currentTrack?.stableId,
            karaokeLineLoopActive: lineLoopActive
        ) else { return }
        await seek(to: target)
        timeABLoopCoordinator.completeJump(at: playbackTime)
        if !timeABLoopCoordinator.isEnabled {
            AppLog.warn(.general, "⚠️ Time AB loop disabled after repeated seek failures")
        }
    }
}
