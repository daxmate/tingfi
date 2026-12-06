// target: ios-only
//
//  SyncPairOutcomePresenter.swift
//  TingFi
//
//  配对结果呈现映射（纯展示值 → 图标名 / 色调 / 文案）：
//  自 SyncQRScannerView 抽出，扫码与手输两页共用；本层只依赖 Foundation，
//  色调由视图层映射成具体 Color（配色语义在 View 侧保持原值）。
//

import Foundation

/// 结果页图标色调（语义化；具体颜色在视图层映射，保持本文件无 SwiftUI 依赖）。
enum SyncOutcomeTone: Equatable {
    case positive
    case warning
    case negative
}

extension SyncPairOutcome {
    /// SF Symbol 图标名。
    var symbol: String {
        switch self {
        case .manualApprovedAwaitingHost, .paired: return "checkmark.circle.fill"
        case .invalidQRCode, .storeFailed, .connectFailed: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.circle.fill"
        case .expired: return "clock.badge.xmark"
        case .hostNotFound: return "wifi.exclamationmark"
        case .connectRejected: return "xmark.circle.fill"
        case .connectTimedOut: return "clock.badge.xmark"
        }
    }

    /// 图标色调（成功 / 警告 / 失败）。
    var tone: SyncOutcomeTone {
        switch self {
        case .manualApprovedAwaitingHost, .paired: return .positive
        case .invalidQRCode, .storeFailed, .expired, .hostNotFound, .connectTimedOut: return .warning
        case .failed, .connectFailed, .connectRejected: return .negative
        }
    }

    /// 结果页标题（已本地化）。
    var title: String {
        switch self {
        case .manualApprovedAwaitingHost, .paired: return "sync_added_title".localized
        case .invalidQRCode: return "sync_scan_failed_title".localized
        case let .failed(failure): return failure.localizedKey.localized
        case .expired: return "sync_expired_title".localized
        case .storeFailed: return "sync_store_failed_title".localized
        case .hostNotFound: return "sync_connect_host_not_found_title".localized
        case .connectRejected: return "sync_connect_rejected_title".localized
        case .connectTimedOut: return "sync_connect_timed_out_title".localized
        case .connectFailed: return "sync_connect_failed_title".localized
        }
    }

    /// 结果页正文（已本地化；storeFailed 直接展示落库失败原因）。
    var message: String {
        switch self {
        case let .manualApprovedAwaitingHost(name):
            return "sync_manual_added_awaiting_host".localized(with: name)
        case .invalidQRCode:
            return "sync_invalid_qr_message".localized
        case let .failed(failure):
            return failure.localizedKey.localized
        case .expired:
            return "sync_expired_message".localized
        case let .storeFailed(detail):
            return detail
        case let .paired(name):
            return "sync_connect_paired_message".localized(with: name)
        case let .hostNotFound(hostName):
            if let hostName, !hostName.isEmpty {
                return "sync_connect_host_not_found_message".localized(with: hostName)
            }
            return "sync_connect_host_not_found_message_none".localized
        case let .connectRejected(reason):
            if let reason, !reason.isEmpty {
                return "sync_connect_rejected_message_detail".localized(with: reason)
            }
            return "sync_connect_rejected_message".localized
        case .connectTimedOut:
            return "sync_connect_timed_out_message".localized
        case let .connectFailed(detail):
            if let detail, !detail.isEmpty {
                return "sync_connect_failed_message_detail".localized(with: detail)
            }
            return "sync_connect_failed_message".localized
        }
    }

    /// 主按钮文案；nil = 不显示按钮（自动回连终端态有专属布局）。
    var actionTitle: String? {
        switch self {
        case .manualApprovedAwaitingHost, .storeFailed:
            return Localized.done
        case .invalidQRCode, .failed, .expired: return "sync_scan_again".localized
        case .paired, .hostNotFound, .connectRejected, .connectTimedOut, .connectFailed:
            return nil
        }
    }
}
