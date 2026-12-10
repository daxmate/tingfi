//
//  GesturePracticeStore.swift
//  TingFi
//
// target: ios-only（帮助中心「手势练习场」的本机通关标记；Mac 无练习场）
//
//  三关各记一个 UserDefaults 布尔值：key 前缀 guide.practice.<level>。
//  只做本机标记，不参与同步（换设备不通用，文案已说明）。
//

import Foundation

/// 练习场关卡（顺序 = 练习顺序）
enum PracticeLevel: String, CaseIterable, Identifiable {
    /// 第 1 关：左右滑切歌
    case swipeTrack
    /// 第 2 关：上滑展开更多控制
    case expandControls
    /// 第 3 关：点歌词进跟唱
    case karaoke

    var id: String { rawValue }
}

/// 练习场通关标记（UserDefaults）。UserDefaults 线程安全，单例/跨并发访问安全。
final class GesturePracticeStore: @unchecked Sendable {
    private let defaults: UserDefaults

    /// key 前缀：\(前缀)<level.rawValue>
    private static let keyPrefix = "guide.practice."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func key(for level: PracticeLevel) -> String {
        keyPrefix + level.rawValue
    }

    /// 该关是否已通过
    func hasPassed(_ level: PracticeLevel) -> Bool {
        defaults.bool(forKey: Self.key(for: level))
    }

    /// 标记该关已通过（幂等）
    func markPassed(_ level: PracticeLevel) {
        defaults.set(true, forKey: Self.key(for: level))
    }

    /// 三关全过
    var isCompleted: Bool {
        PracticeLevel.allCases.allSatisfy { hasPassed($0) }
    }

    /// 清空全部通关标记（重新练一遍）
    func reset() {
        for level in PracticeLevel.allCases {
            defaults.removeObject(forKey: Self.key(for: level))
        }
    }
}
