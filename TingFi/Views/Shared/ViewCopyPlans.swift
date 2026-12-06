// target: ios-only
//
//  ViewCopyPlans.swift
//  TingFi
//
//  视图层「文案判定」的纯函数集合（Views 片 D，2026-12-06）：
//  回收区（汇总 / 副标题 / 彻底删除确认 / 结果）、数据备份确认、播放顺序 / 睡眠定时。
//
//  为什么独立成文件：这些 switch 原先长在 View 里，分支多、边界（0 分钟 / 无日期 /
//  失败计数）无法单测；而「彻底删除 N 项、释放 X」是用户授权删文件的唯一依据，
//  数字算错 = 误导用户。抽成 Foundation-only 类型后，视图只做「取计划 → 拼本地化」，
//  测试直接断言枚举与参数。
//
//  口径：**本文件只产出「枚举 + 参数 + 文案键」，绝不调用 `.localized`** ——
//  结果不受当前语言影响，测试断言语义而不是文案；键在视图侧拼装，与原实现逐字节一致。
//
//  依赖方向：叶子（只 import Foundation），但可复用 Services 的唯一实现
//  （`ReclaimAreaCatalog.totalByteSize`），不在这里另写第二份求和 / 图标映射。
//
import Foundation

// MARK: - D1 回收区

enum ReclaimAreaCopy {
    /// 列表底部汇总：「N 项 · 占用」。
    struct Summary: Equatable {
        let key: String
        let count: Int
        let byteSize: Int64
    }

    /// 条目副标题：只有读到修改时间才拼日期（读不到 → 仅占用）。
    enum Subtitle: Equatable {
        case sizeOnly(size: String)
        case sizeAndDate(size: String, date: Date)
    }

    /// 彻底删除的范围：行内左滑单条 = `.selected`；底部「清空」= `.all`。
    enum PurgeTarget: Equatable {
        case selected
        case all
    }

    /// 二次确认文案：范围决定键，条目数 / 总占用决定参数。
    struct PurgeConfirmation: Equatable {
        let key: String
        let target: PurgeTarget
        let count: Int
        let byteSize: Int64
    }

    /// 操作结果：恢复与彻底删除共用「失败数后缀」，避免两处各拼一遍。
    struct OperationMessage: Equatable {
        enum Body: Equatable {
            /// 恢复：已恢复 / 跳过（失败数在 `failureCount`）。
            case restore(restored: Int, skipped: Int)
            /// 彻底删除：删除数 / 释放字节（失败数在 `failureCount`）。
            case purge(deleted: Int, freedBytes: Int64)
        }

        let body: Body
        /// > 0 才追加「· N 项失败」；nil = 不追加（0 与负数都不显示后缀）。
        let failureCount: Int?

        var key: String {
            switch body {
            case .restore: return "reclaim_restore_result"
            case .purge: return "reclaim_purge_result"
            }
        }
    }

    static let summaryKey = "reclaim_area_summary"
    static let purgeSelectedKey = "reclaim_purge_confirm_message"
    static let purgeAllKey = "reclaim_purge_all_confirm_message"
    static let failureKey = "reclaim_operation_failed"

    static func summary(_ entries: [ReclaimAreaEntry]) -> Summary {
        Summary(
            key: summaryKey,
            count: entries.count,
            byteSize: ReclaimAreaCatalog.totalByteSize(of: entries)
        )
    }

    static func subtitle(sizeText: String, modificationDate: Date?) -> Subtitle {
        guard let modificationDate else { return .sizeOnly(size: sizeText) }
        return .sizeAndDate(size: sizeText, date: modificationDate)
    }

    /// 确认文案的数量 / 占用按**本次将被删除的条目**算（不是整个回收区：
    /// `.selected` 只删选中项，`.all` 才等于全部）。
    static func purgeConfirmation(_ target: PurgeTarget, items: [ReclaimAreaEntry]) -> PurgeConfirmation {
        let key: String
        switch target {
        case .selected: key = purgeSelectedKey
        case .all: key = purgeAllKey
        }
        return PurgeConfirmation(
            key: key,
            target: target,
            count: items.count,
            byteSize: ReclaimAreaCatalog.totalByteSize(of: items)
        )
    }

    static func restoreResult(restored: Int, skipped: Int, failed: Int) -> OperationMessage {
        OperationMessage(
            body: .restore(restored: restored, skipped: skipped),
            failureCount: failed > 0 ? failed : nil
        )
    }

    static func purgeResult(deleted: Int, freedBytes: Int64, failed: Int) -> OperationMessage {
        OperationMessage(
            body: .purge(deleted: deleted, freedBytes: freedBytes),
            failureCount: failed > 0 ? failed : nil
        )
    }
}

// MARK: - D2 数据与备份确认

enum BackupConfirmationCopy {
    /// 需要二次确认的两类操作；`nil` = 没有待确认操作。
    enum Kind: Equatable {
        case importArchive
        case restoreArchive
    }

    enum Title: Equatable {
        case importArchive
        case restoreArchive
        case none

        /// nil = 没有弹窗，也就没有标题（原实现返回空串，视图按 `?? ""` 还原）。
        var key: String? {
            switch self {
            case .importArchive: return "library_import_confirm_title"
            case .restoreArchive: return "library_restore_confirm_title"
            case .none: return nil
            }
        }
    }

    enum ButtonTitle: Equatable {
        case importArchive
        case restoreArchive
        case none

        var key: String {
            switch self {
            case .importArchive: return "import"
            case .restoreArchive: return "library_restore_action"
            case .none: return "ok"
            }
        }
    }

    enum Message: Equatable {
        case importArchive
        case restoreArchive
        case none

        /// nil = 没有弹窗，也就没有正文。
        var key: String? {
            switch self {
            case .importArchive: return "library_import_confirm_message"
            case .restoreArchive: return "library_restore_confirm_message"
            case .none: return nil
            }
        }
    }

    struct Plan: Equatable {
        let presented: Bool
        let title: Title
        let buttonTitle: ButtonTitle
        let message: Message
    }

    /// 忙碌时压住弹窗（原实现的 `confirmation != nil && !isBusy`）。
    static func plan(kind: Kind?, isBusy: Bool) -> Plan {
        switch kind {
        case .importArchive:
            return Plan(
                presented: !isBusy,
                title: .importArchive,
                buttonTitle: .importArchive,
                message: .importArchive
            )
        case .restoreArchive:
            return Plan(
                presented: !isBusy,
                title: .restoreArchive,
                buttonTitle: .restoreArchive,
                message: .restoreArchive
            )
        case nil:
            return Plan(presented: false, title: .none, buttonTitle: .none, message: .none)
        }
    }
}

// MARK: - D3 播放器控制

enum PlayerControlCopy {
    /// 播放顺序按钮的 a11y 文案与「是否处于非默认态（着色）」。
    /// 图标不在这里：唯一入口是 `PlaybackOrderMode.systemImageName`
    /// （形状契约见 PlaybackOrderIconContractTests，视图不得自建第二份映射）。
    struct PlayOrder: Equatable {
        let accessibilityKey: String
        let isActive: Bool
    }

    /// 睡眠定时菜单里的当前状态行。
    enum SleepTimer: Equatable {
        /// 无状态可显示（未激活；或已激活但既无剩余分钟也非「本曲结束」）。
        case inactive
        /// 倒计时剩余分钟（0 = 已归零的瞬间，仍显示 0，不在这里二次钳到 1）。
        case remaining(minutes: Int)
        case endOfTrack

        var statusKey: String? {
            switch self {
            case .inactive: return nil
            case .remaining: return PlayerControlCopy.sleepRemainingKey
            case .endOfTrack: return PlayerControlCopy.sleepEndOfTrackKey
            }
        }

        var minutes: Int? {
            if case let .remaining(minutes) = self { return minutes }
            return nil
        }
    }

    static let sleepRemainingKey = "sleep_timer_remaining_minutes"
    static let sleepEndOfTrackKey = "sleep_timer_end_of_track_active"

    static func playOrder(_ mode: PlaybackOrderMode) -> PlayOrder {
        switch mode {
        case .sequential:
            return PlayOrder(accessibilityKey: "play_order_sequential", isActive: false)
        case .shuffle:
            return PlayOrder(accessibilityKey: "play_order_shuffle", isActive: true)
        case .repeatAll:
            return PlayOrder(accessibilityKey: "play_order_repeat_all", isActive: true)
        case .repeatOne:
            return PlayOrder(accessibilityKey: "play_order_repeat_one", isActive: true)
        }
    }

    /// - Parameters:
    ///   - active: 是否任一睡眠定时激活（倒计时结束时间已设 / 播完当前曲停）
    ///   - remainingMinutes: 控制器给出的剩余分钟（`remainingMinutesDisplay`，正常 ≥ 1）
    ///   - isEndOfTrack: 是否为「本曲结束」模式
    /// 判定顺序与原实现一致：先剩余分钟，再「本曲结束」。
    /// 剩余分钟 ≤ 0 时钳到 0：0 只出现在倒计时归零的瞬间（控制器保证显示值 ≥ 1），
    /// 视图不能把它当成「未激活」而整行消失，也不能钳到 1（会倒着涨）。
    static func sleepTimer(active: Bool, remainingMinutes: Int?, isEndOfTrack: Bool) -> SleepTimer {
        guard active else { return .inactive }
        if let remainingMinutes { return .remaining(minutes: max(0, remainingMinutes)) }
        if isEndOfTrack { return .endOfTrack }
        return .inactive
    }
}
