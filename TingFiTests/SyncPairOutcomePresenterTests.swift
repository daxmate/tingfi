//
//  SyncPairOutcomePresenterTests.swift
//  TingFiTests
//
//  配对结果呈现映射（图标 / 色调 / 标题 / 正文 / 按钮文案）逐 case 防回归：
//  覆盖 SyncPairOutcome 全部 10 个 case × 5 个属性；带关联值 case 用真实值
//  断言插值结果（含 hostNotFound / connectRejected / connectFailed 的
//  nil / 空串兜底分支）。
//

import Foundation
import Testing

@testable import TingFi

struct SyncPairOutcomePresenterTests {
    // MARK: - 成功类

    @Test("manualApprovedAwaitingHost：成功图标/绿色标题/带设备名正文/完成按钮")
    func manualApprovedAwaitingHostPresentation() {
        let outcome = SyncPairOutcome.manualApprovedAwaitingHost(name: "MacBook Pro")
        #expect(outcome.symbol == "checkmark.circle.fill")
        #expect(outcome.tone == .positive)
        #expect(outcome.title == "sync_added_title".localized)
        #expect(outcome.message == "sync_manual_added_awaiting_host".localized(with: "MacBook Pro"))
        #expect(outcome.message.contains("MacBook Pro"))
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == Localized.done)
    }

    @Test("paired：成功图标/绿色/带设备名正文/无按钮")
    func pairedPresentation() {
        let outcome = SyncPairOutcome.paired(name: "Studio Mac")
        #expect(outcome.symbol == "checkmark.circle.fill")
        #expect(outcome.tone == .positive)
        #expect(outcome.title == "sync_added_title".localized)
        #expect(outcome.message == "sync_connect_paired_message".localized(with: "Studio Mac"))
        #expect(outcome.message.contains("Studio Mac"))
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == nil)
    }

    // MARK: - 本地失败类

    @Test("invalidQRCode：警示三角/橙色/二维码无效文案/重试按钮")
    func invalidQRCodePresentation() {
        let outcome = SyncPairOutcome.invalidQRCode
        #expect(outcome.symbol == "exclamationmark.triangle.fill")
        #expect(outcome.tone == .warning)
        #expect(outcome.title == "sync_scan_failed_title".localized)
        #expect(outcome.message == "sync_invalid_qr_message".localized)
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == "sync_scan_again".localized)
    }

    @Test("failed：叉号/红色/失败原因文案（标题与正文同源）")
    func failedPresentation() {
        let outcome = SyncPairOutcome.failed(.fingerprintMismatch)
        #expect(outcome.symbol == "xmark.circle.fill")
        #expect(outcome.tone == .negative)
        #expect(outcome.title == "sync_failure_fingerprint_mismatch".localized)
        #expect(outcome.message == "sync_failure_fingerprint_mismatch".localized)
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == "sync_scan_again".localized)
    }

    @Test("expired：时钟叉号/橙色/过期文案/重试按钮")
    func expiredPresentation() {
        let outcome = SyncPairOutcome.expired("MacBook")
        #expect(outcome.symbol == "clock.badge.xmark")
        #expect(outcome.tone == .warning)
        #expect(outcome.title == "sync_expired_title".localized)
        #expect(outcome.message == "sync_expired_message".localized)
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == "sync_scan_again".localized)
    }

    @Test("storeFailed：警示三角/橙色/直接展示落库失败原因/完成按钮")
    func storeFailedPresentation() {
        let outcome = SyncPairOutcome.storeFailed("磁盘已满")
        #expect(outcome.symbol == "exclamationmark.triangle.fill")
        #expect(outcome.tone == .warning)
        #expect(outcome.title == "sync_store_failed_title".localized)
        #expect(outcome.message == "磁盘已满")
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == Localized.done)
    }

    // MARK: - 自动回连失败类

    @Test("hostNotFound（有主机名）：wifi 警示/橙色/带主机名正文/无按钮")
    func hostNotFoundWithNamePresentation() {
        let outcome = SyncPairOutcome.hostNotFound(hostName: "Living Room")
        #expect(outcome.symbol == "wifi.exclamationmark")
        #expect(outcome.tone == .warning)
        #expect(outcome.title == "sync_connect_host_not_found_title".localized)
        #expect(outcome.message == "sync_connect_host_not_found_message".localized(with: "Living Room"))
        #expect(outcome.message.contains("Living Room"))
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == nil)
    }

    @Test("hostNotFound（无/空主机名）：兜底文案，图标色调不变")
    func hostNotFoundWithoutNamePresentation() {
        for outcome in [SyncPairOutcome.hostNotFound(hostName: nil), SyncPairOutcome.hostNotFound(hostName: "")] {
            #expect(outcome.symbol == "wifi.exclamationmark")
            #expect(outcome.tone == .warning)
            #expect(outcome.title == "sync_connect_host_not_found_title".localized)
            #expect(outcome.message == "sync_connect_host_not_found_message_none".localized)
            #expect(!outcome.message.isEmpty)
            #expect(outcome.actionTitle == nil)
        }
    }

    @Test("connectRejected（有原因）：叉号/红色/带原因正文/无按钮")
    func connectRejectedWithReasonPresentation() {
        let outcome = SyncPairOutcome.connectRejected(reason: "对方已取消")
        #expect(outcome.symbol == "xmark.circle.fill")
        #expect(outcome.tone == .negative)
        #expect(outcome.title == "sync_connect_rejected_title".localized)
        #expect(outcome.message == "sync_connect_rejected_message_detail".localized(with: "对方已取消"))
        #expect(outcome.message.contains("对方已取消"))
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == nil)
    }

    @Test("connectRejected（无/空原因）：兜底文案，图标色调不变")
    func connectRejectedWithoutReasonPresentation() {
        for outcome in [SyncPairOutcome.connectRejected(reason: nil), SyncPairOutcome.connectRejected(reason: "")] {
            #expect(outcome.symbol == "xmark.circle.fill")
            #expect(outcome.tone == .negative)
            #expect(outcome.title == "sync_connect_rejected_title".localized)
            #expect(outcome.message == "sync_connect_rejected_message".localized)
            #expect(!outcome.message.isEmpty)
            #expect(outcome.actionTitle == nil)
        }
    }

    @Test("connectTimedOut：时钟叉号/橙色/超时文案/无按钮")
    func connectTimedOutPresentation() {
        let outcome = SyncPairOutcome.connectTimedOut
        #expect(outcome.symbol == "clock.badge.xmark")
        #expect(outcome.tone == .warning)
        #expect(outcome.title == "sync_connect_timed_out_title".localized)
        #expect(outcome.message == "sync_connect_timed_out_message".localized)
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == nil)
    }

    @Test("connectFailed（有详情）：警示三角/红色/带详情正文/无按钮")
    func connectFailedWithDetailPresentation() {
        let outcome = SyncPairOutcome.connectFailed(detail: "握手失败")
        #expect(outcome.symbol == "exclamationmark.triangle.fill")
        #expect(outcome.tone == .negative)
        #expect(outcome.title == "sync_connect_failed_title".localized)
        #expect(outcome.message == "sync_connect_failed_message_detail".localized(with: "握手失败"))
        #expect(outcome.message.contains("握手失败"))
        #expect(!outcome.message.isEmpty)
        #expect(outcome.actionTitle == nil)
    }

    @Test("connectFailed（无/空详情）：兜底文案，图标色调不变")
    func connectFailedWithoutDetailPresentation() {
        for outcome in [SyncPairOutcome.connectFailed(detail: nil), SyncPairOutcome.connectFailed(detail: "")] {
            #expect(outcome.symbol == "exclamationmark.triangle.fill")
            #expect(outcome.tone == .negative)
            #expect(outcome.title == "sync_connect_failed_title".localized)
            #expect(outcome.message == "sync_connect_failed_message".localized)
            #expect(!outcome.message.isEmpty)
            #expect(outcome.actionTitle == nil)
        }
    }
}
