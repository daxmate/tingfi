//
//  TrackDeletionFeedback.swift
//  TingFi
//
//  iOS 删除动作的结果反馈（2026-12-08 批 5，审计 E02）：`TrackDeletionService.Outcome` →
//  顶部提示条文案的**唯一实现**。各删除入口只调 `present(_:actionFeedback:)`，
//  不各自复制「成功几首 / 失败几首」的判断，避免同一语义多处漂移。
//
//  口径：
//    · 全部成功：`didSucceed`（1 首用单数文案，不念数字；N 首给「已删除 N 首」）；
//    · 部分失败：`didFail`（「N 首删除失败，另 M 首已删除」）；
//    · 全部失败：`didFail`（单首用单数文案，多首念数字）；
//    · 0 首删除且 0 失败（没有可处理项）：不提示，避免空噪音。
//
// target: ios-only
//

import Foundation

/// 删除结果 → 用户可见反馈（唯一实现）。
@MainActor
enum TrackDeletionFeedback {
    /// 按 `Outcome` 给一次反馈（批量只给一次汇总）。
    static func present(_ outcome: TrackDeletionService.Outcome, actionFeedback: ActionFeedbackCenter) {
        if outcome.failed == 0 {
            guard outcome.deleted > 0 else { return }
            if outcome.deleted == 1 {
                actionFeedback.didSucceed("feedback_delete_success_one".localized)
            } else {
                actionFeedback.didSucceed("feedback_delete_success_many".localized(with: outcome.deleted))
            }
            return
        }

        if outcome.deleted > 0 {
            actionFeedback.didFail(
                "feedback_delete_partial".localized(with: outcome.failed, outcome.deleted)
            )
        } else if outcome.failed == 1 {
            actionFeedback.didFail("feedback_delete_failed_one".localized)
        } else {
            actionFeedback.didFail("feedback_delete_failed_many".localized(with: outcome.failed))
        }
    }
}
