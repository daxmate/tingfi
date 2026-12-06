//
//  ViewCopyPlansTests.swift
//  TingFiTests
//
//  Views/Shared/ViewCopyPlans.swift 的防回归测试（Views 片 D，2026-12-06）：
//  回收区（汇总 / 副标题 / 彻底删除确认 / 结果）、数据备份确认、播放器顺序 / 睡眠定时。
//
//  这些文案是「彻底删除 N 项、释放 X」的授权依据 —— 数字 / 分支错位 = 误导用户，
//  所以每个 switch 的每个 case（含 nil / 0 边界）都有一条断言。
//
import Foundation
import Testing
@testable import TingFi

struct ViewCopyPlansTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private static func entry(_ name: String, bytes: Int64, date: Date? = nil) -> ReclaimAreaEntry {
        ReclaimAreaEntry(
            url: URL(fileURLWithPath: "/tmp/reclaim/\(name)"),
            byteSize: bytes,
            modificationDate: date
        )
    }

    // MARK: - D1 回收区 · 汇总

    @Test("汇总：空回收区 → 0 项 / 0 字节")
    func summaryOfEmptyArea() {
        let plan = ReclaimAreaCopy.summary([])
        #expect(plan == ReclaimAreaCopy.Summary(key: "reclaim_area_summary", count: 0, byteSize: 0))
    }

    @Test("汇总：条目数与占用按全部条目求和")
    func summarySumsAllEntries() {
        let entries = [
            Self.entry("a.m4a", bytes: 100),
            Self.entry("b.flac", bytes: 250),
            Self.entry("c.mp3", bytes: 1_000),
        ]
        let plan = ReclaimAreaCopy.summary(entries)
        #expect(plan.key == "reclaim_area_summary")
        #expect(plan.count == 3)
        #expect(plan.byteSize == 1_350)
    }

    // MARK: - D1 回收区 · 副标题

    @Test("副标题：没有修改时间 → 仅占用")
    func subtitleWithoutDate() {
        let plan = ReclaimAreaCopy.subtitle(sizeText: "1.2 MB", modificationDate: nil)
        #expect(plan == .sizeOnly(size: "1.2 MB"))
    }

    @Test("副标题：有修改时间 → 占用 + 日期（日期原样透传，交给视图格式化）")
    func subtitleWithDate() {
        let plan = ReclaimAreaCopy.subtitle(sizeText: "1.2 MB", modificationDate: Self.fixedDate)
        #expect(plan == .sizeAndDate(size: "1.2 MB", date: Self.fixedDate))
    }

    // MARK: - D1 回收区 · 彻底删除确认

    @Test("删除选中项：键 = 选中版，数量 / 占用只算本次删除的条目")
    func purgeSelectedCountsOnlySelection() {
        let selected = [
            Self.entry("a.m4a", bytes: 10),
            Self.entry("b.m4a", bytes: 20),
        ]
        let plan = ReclaimAreaCopy.purgeConfirmation(.selected, items: selected)
        #expect(plan.key == "reclaim_purge_confirm_message")
        #expect(plan.target == .selected)
        #expect(plan.count == 2)
        #expect(plan.byteSize == 30)
    }

    @Test("清空回收区：键 = 全部版，数量 / 占用 = 整个回收区")
    func purgeAllCountsEverything() {
        let all = [
            Self.entry("a.m4a", bytes: 10),
            Self.entry("b.m4a", bytes: 20),
            Self.entry("c.m4a", bytes: 30),
        ]
        let plan = ReclaimAreaCopy.purgeConfirmation(.all, items: all)
        #expect(plan.key == "reclaim_purge_all_confirm_message")
        #expect(plan.target == .all)
        #expect(plan.count == 3)
        #expect(plan.byteSize == 60)
    }

    @Test("删除选中项：0 条（按钮本应禁用）也不谎报数量")
    func purgeSelectedEmpty() {
        let plan = ReclaimAreaCopy.purgeConfirmation(.selected, items: [])
        #expect(plan == ReclaimAreaCopy.PurgeConfirmation(
            key: "reclaim_purge_confirm_message",
            target: .selected,
            count: 0,
            byteSize: 0
        ))
    }

    // MARK: - D1 回收区 · 操作结果（恢复 / 彻底删除共用一个失败后缀）

    @Test("恢复结果：全部成功 → 无失败后缀")
    func restoreResultWithoutFailures() {
        let plan = ReclaimAreaCopy.restoreResult(restored: 3, skipped: 1, failed: 0)
        #expect(plan.key == "reclaim_restore_result")
        #expect(plan.body == .restore(restored: 3, skipped: 1))
        #expect(plan.failureCount == nil)
    }

    @Test("恢复结果：有失败 → 失败数单独带出（由视图统一拼「· N 项失败」）")
    func restoreResultWithFailures() {
        let plan = ReclaimAreaCopy.restoreResult(restored: 0, skipped: 2, failed: 4)
        #expect(plan.key == "reclaim_restore_result")
        #expect(plan.body == .restore(restored: 0, skipped: 2))
        #expect(plan.failureCount == 4)
    }

    @Test("彻底删除结果：无失败 / 有失败两条分支")
    func purgeResultBranches() {
        let clean = ReclaimAreaCopy.purgeResult(deleted: 5, freedBytes: 2_048, failed: 0)
        #expect(clean.key == "reclaim_purge_result")
        #expect(clean.body == .purge(deleted: 5, freedBytes: 2_048))
        #expect(clean.failureCount == nil)

        let partial = ReclaimAreaCopy.purgeResult(deleted: 5, freedBytes: 2_048, failed: 2)
        #expect(partial.key == "reclaim_purge_result")
        #expect(partial.failureCount == 2)
    }

    @Test("失败数为负（不应出现）也不追加后缀")
    func negativeFailureCountIsIgnored() {
        #expect(ReclaimAreaCopy.restoreResult(restored: 1, skipped: 0, failed: -1).failureCount == nil)
        #expect(ReclaimAreaCopy.purgeResult(deleted: 1, freedBytes: 0, failed: -1).failureCount == nil)
    }

    // MARK: - D2 备份 / 恢复确认

    @Test("导入确认：标题 / 按钮 / 正文三处都指向导入")
    func backupPlanImport() {
        let plan = BackupConfirmationCopy.plan(kind: .importArchive, isBusy: false)
        #expect(plan.presented)
        #expect(plan.title == .importArchive)
        #expect(plan.buttonTitle == .importArchive)
        #expect(plan.message == .importArchive)
        #expect(plan.title.key == "library_import_confirm_title")
        #expect(plan.buttonTitle.key == "import")
        #expect(plan.message.key == "library_import_confirm_message")
    }

    @Test("恢复确认：标题 / 按钮 / 正文三处都指向恢复（错位 = 用「导入」说明删库操作）")
    func backupPlanRestore() {
        let plan = BackupConfirmationCopy.plan(kind: .restoreArchive, isBusy: false)
        #expect(plan.presented)
        #expect(plan.title == .restoreArchive)
        #expect(plan.buttonTitle == .restoreArchive)
        #expect(plan.message == .restoreArchive)
        #expect(plan.title.key == "library_restore_confirm_title")
        #expect(plan.buttonTitle.key == "library_restore_action")
        #expect(plan.message.key == "library_restore_confirm_message")
    }

    @Test("无待确认操作：不弹窗，标题 / 正文为空，按钮回落「确定」")
    func backupPlanNone() {
        let plan = BackupConfirmationCopy.plan(kind: nil, isBusy: false)
        #expect(!plan.presented)
        #expect(plan.title == .none)
        #expect(plan.buttonTitle == .none)
        #expect(plan.message == .none)
        #expect(plan.title.key == nil)
        #expect(plan.buttonTitle.key == "ok")
        #expect(plan.message.key == nil)
    }

    @Test("忙碌时压住弹窗，但文案仍按种类给出（恢复原实现的计算顺序）")
    func backupPlanBusySuppressesPresentation() {
        let plan = BackupConfirmationCopy.plan(kind: .restoreArchive, isBusy: true)
        #expect(!plan.presented)
        #expect(plan.title == .restoreArchive)
        #expect(plan.buttonTitle == .restoreArchive)
        #expect(plan.message == .restoreArchive)
    }

    // MARK: - D3 播放顺序

    @Test("播放顺序：顺序态 = 默认，不着色")
    func playOrderSequential() {
        let plan = PlayerControlCopy.playOrder(.sequential)
        #expect(plan.accessibilityKey == "play_order_sequential")
        #expect(!plan.isActive)
    }

    @Test("播放顺序：随机 / 循环列表 / 单曲循环都着色，各用各的 a11y 键")
    func playOrderNonDefaultModes() {
        let shuffle = PlayerControlCopy.playOrder(.shuffle)
        #expect(shuffle.accessibilityKey == "play_order_shuffle")
        #expect(shuffle.isActive)

        let repeatAll = PlayerControlCopy.playOrder(.repeatAll)
        #expect(repeatAll.accessibilityKey == "play_order_repeat_all")
        #expect(repeatAll.isActive)

        let repeatOne = PlayerControlCopy.playOrder(.repeatOne)
        #expect(repeatOne.accessibilityKey == "play_order_repeat_one")
        #expect(repeatOne.isActive)
    }

    // MARK: - D3 睡眠定时

    @Test("睡眠定时：未激活 → 不显示状态行")
    func sleepTimerInactive() {
        let plan = PlayerControlCopy.sleepTimer(active: false, remainingMinutes: nil, isEndOfTrack: false)
        #expect(plan == .inactive)
        #expect(plan.statusKey == nil)
        #expect(plan.minutes == nil)
    }

    @Test("睡眠定时：倒计时 → 「剩余 N 分钟」")
    func sleepTimerRemaining() {
        let plan = PlayerControlCopy.sleepTimer(active: true, remainingMinutes: 25, isEndOfTrack: false)
        #expect(plan == .remaining(minutes: 25))
        #expect(plan.statusKey == "sleep_timer_remaining_minutes")
        #expect(plan.minutes == 25)
    }

    @Test("睡眠定时：0 分钟边界仍显示「剩余 0 分钟」，不得当成未激活而消失")
    func sleepTimerZeroMinutes() {
        let plan = PlayerControlCopy.sleepTimer(active: true, remainingMinutes: 0, isEndOfTrack: false)
        #expect(plan == .remaining(minutes: 0))
        #expect(plan.statusKey == "sleep_timer_remaining_minutes")
        #expect(plan.minutes == 0)
    }

    @Test("睡眠定时：负分钟（不应出现）钳到 0，不倒着涨也不消失")
    func sleepTimerNegativeMinutes() {
        let plan = PlayerControlCopy.sleepTimer(active: true, remainingMinutes: -3, isEndOfTrack: false)
        #expect(plan == .remaining(minutes: 0))
        #expect(plan.minutes == 0)
    }

    @Test("睡眠定时：播完当前曲停 → 「本曲结束」文案")
    func sleepTimerEndOfTrack() {
        let plan = PlayerControlCopy.sleepTimer(active: true, remainingMinutes: nil, isEndOfTrack: true)
        #expect(plan == .endOfTrack)
        #expect(plan.statusKey == "sleep_timer_end_of_track_active")
        #expect(plan.minutes == nil)
    }

    @Test("睡眠定时：激活但既无剩余分钟也非本曲结束 → 无状态行（与旧实现一致）")
    func sleepTimerActiveWithoutStatus() {
        let plan = PlayerControlCopy.sleepTimer(active: true, remainingMinutes: nil, isEndOfTrack: false)
        #expect(plan == .inactive)
        #expect(plan.statusKey == nil)
    }

    @Test("睡眠定时：剩余分钟优先于「本曲结束」（旧实现先判分钟）")
    func sleepTimerMinutesTakePrecedence() {
        let plan = PlayerControlCopy.sleepTimer(active: true, remainingMinutes: 7, isEndOfTrack: true)
        #expect(plan == .remaining(minutes: 7))
    }

    // MARK: - 形状契约：本文件不本地化（否则测试受当前语言影响）

    @Test("ViewCopyPlans 不调用 .localized（只出键与参数）")
    func planFileDoesNotLocalize() {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TingFi/Views/Shared/ViewCopyPlans.swift")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else {
            Issue.record("读不到 ViewCopyPlans.swift：\(file.path)")
            return
        }
        let hits = source.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .filter { $0.contains(".localized") }
        #expect(hits.isEmpty, "纯文案判定不得调用 .localized（会受语言环境影响）：\(hits)")
    }
}
