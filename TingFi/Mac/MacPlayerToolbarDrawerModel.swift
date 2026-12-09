//
//  MacPlayerToolbarDrawerModel.swift
//  TingFi
//  TingFiMac target only.
//
//  播放工具栏折叠容器的**纯逻辑口径**（无 SwiftUI 依赖；TingFiMacTests 直接编译本文件单测）：
//    · 收起态 transport 行右侧固定显示哪些控件（收藏 / 队列 / 音量）
//    · 收起态 A-B 运行徽标的显示条件
//    · A-B 打点草稿（B 必须 > A；清除后无区间）
//    · 展开 / 收起状态的 UserDefaults 记忆
//    · 设置项（片段循环开关 + 三个固定开关）到运行时配置的映射
//
//  视图侧只看本文件的结果，不自己复制判定（单一实现）。设置字段同名映射见
//  `MacPlayerToolbarSettings(settings: DeleteSettings)`（在 Drawer 视图文件里补，
//  以保持本文件只依赖 Foundation）。
//

import Foundation

// MARK: - 收起态固定显示项

/// 收起态可固定在 transport 行右侧的控件（顺序即展示顺序：收藏 → 队列 → 音量）。
enum MacToolbarPinnedControl: String, CaseIterable, Sendable {
    case favorite
    case queue
    case volume
}

/// 折叠容器可见性口径。
enum MacToolbarDrawerVisibility {
    /// 收起态 transport 行右侧固定显示的控件（顺序固定，与设置开关的书写顺序一致）。
    static func collapsedPinnedControls(
        pinFavorite: Bool,
        pinQueue: Bool,
        pinVolume: Bool
    ) -> [MacToolbarPinnedControl] {
        var controls: [MacToolbarPinnedControl] = []
        if pinFavorite { controls.append(.favorite) }
        if pinQueue { controls.append(.queue) }
        if pinVolume { controls.append(.volume) }
        return controls
    }

    /// 收起态 A-B 徽标：只有「收起 + 有区间 + 循环开着」才显示。
    /// 展开态由容器内的循环按钮本身表达，不重复挂徽标（用户拍板：避免一个状态两处显示）。
    static func showsABBadge(isExpanded: Bool, hasInterval: Bool, isEnabled: Bool) -> Bool {
        !isExpanded && hasInterval && isEnabled
    }
}

// MARK: - 收起态固定项的空间取舍（2026-12-09 三排对齐）

/// 收起态 transport 行右侧固定项的取舍口径（纯函数，可单测）。
///
/// 三排统一到 420 内容宽后，居中 transport 的两侧各只剩约 `(420 - 136) / 2 = 142pt`。
/// 固定项 + 展开箭头从内容右缘向左排，**不能压到居中的播放键**（上一版「贴近播放键」
/// 的问题就出在这里：右栏一宽，固定项就顶到 transport 旁边）。
///
/// 取舍规则（用户口径「优先保留图标项」）：
/// - 收藏 / 队列是 16pt 图标项，恒定保留；
/// - 音量项（喇叭 16 + 8 间距 + 最小滑杆 44 = 68）只在整组不越界时显示；
/// - 越界时不挤压图标、只隐藏音量滑杆——展开工具栏后仍有完整音量控件，不会失去能力。
enum MacToolbarCollapsedLayout {
    /// 居中 transport 三键的估算占宽：22（⏮）+ 44（⏸/▶）+ 22（⏭）+ 两处 24 间距。
    static let transportCoreWidth: CGFloat = 136
    /// 图标项（收藏 / 队列）占宽：16pt 图标 + 按钮内容区
    static let iconItemWidth: CGFloat = 22
    /// 音量项最小占宽：16 喇叭 + 8 间距 + 44 最小滑杆
    static let volumeItemWidth: CGFloat = 68
    /// 展开 / 收起箭头占宽（MacToolbarChevron 的 22×22）
    static let chevronWidth: CGFloat = 22
    /// 收起态固定项间距（transport 行用 space12）
    static let itemSpacing: CGFloat = 12

    /// 按内容宽度筛出收起态可显示的固定项（保留入参顺序）。
    ///
    /// - Parameters:
    ///   - controls: 设置决定的全量固定项（顺序：收藏 → 队列 → 音量）。
    ///   - contentWidth: 三排统一内容宽度（`MacPlayerMetrics.contentWidth(availableWidth:)`）。
    /// - Returns: 可安全显示的子集；非有限宽度时只保留图标项（保守）。
    static func fittedControls(
        _ controls: [MacToolbarPinnedControl],
        contentWidth: CGFloat
    ) -> [MacToolbarPinnedControl] {
        guard contentWidth.isFinite, contentWidth > 0 else {
            return controls.filter { $0 != .volume }
        }
        // 居中 transport 右缘到内容右缘的可用宽度
        let trailingWidth = (contentWidth - transportCoreWidth) / 2
        let iconControls = controls.filter { $0 != .volume }
        let iconClusterWidth = CGFloat(iconControls.count) * (iconItemWidth + itemSpacing) + chevronWidth
        let withVolumeWidth = iconClusterWidth + volumeItemWidth + itemSpacing

        if controls.contains(.volume), withVolumeWidth <= trailingWidth {
            return controls
        }
        return iconControls
    }
}

// MARK: - 运行时配置（设置项映射）

/// 播放工具栏运行时配置（值类型，便于单测各 pin 组合）。
struct MacPlayerToolbarSettings: Equatable, Sendable {
    /// 「显示片段循环（A-B）」默认关。
    var showABLoopControls: Bool = false
    /// 收起时固定显示：收藏 / 队列 / 音量，默认全关。
    var pinFavoriteWhenCollapsed: Bool = false
    var pinQueueWhenCollapsed: Bool = false
    var pinVolumeWhenCollapsed: Bool = false

    /// 收起态 transport 行右侧的固定项（顺序由口径函数决定，不在这里再排）。
    var collapsedPinnedControls: [MacToolbarPinnedControl] {
        MacToolbarDrawerVisibility.collapsedPinnedControls(
            pinFavorite: pinFavoriteWhenCollapsed,
            pinQueue: pinQueueWhenCollapsed,
            pinVolume: pinVolumeWhenCollapsed
        )
    }
}

// MARK: - 展开 / 收起记忆（全局，不跟窗口）

/// 折叠容器的展开状态落点：UserDefaults 全局记忆（用户拍板：不跟窗口）。
enum MacPlayerToolbarDrawerState {
    static let expandedStorageKey = "tingfi.mac.playerToolbarDrawerExpanded"

    /// 默认收起（false）。
    static func loadExpanded(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: expandedStorageKey)
    }

    static func saveExpanded(_ expanded: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(expanded, forKey: expandedStorageKey)
    }
}

// MARK: - A-B 区间与打点草稿

/// A-B 区间（秒，语义 [start, end)）；与引擎的 TimeABLoop 同构，单独定义是为了
/// 本文件不依赖 Models/TimeABLoop.swift（测试包只编本文件 + Foundation）。
struct MacABInterval: Equatable, Sendable {
    let start: TimeInterval
    let end: TimeInterval

    var duration: TimeInterval { end - start }
}

/// A-B 打点草稿：A 点先落、B 点用「当前播放位置」校验后落。
///
/// 为什么需要草稿：引擎只接受**完整区间**（setTimeABLoop(start:end:)），
/// 用户先打 A、过一会儿再打 B，中间这段时间的 A 点必须有个去处。
struct MacABLoopDraft: Equatable, Sendable {
    private(set) var aPoint: TimeInterval?
    private(set) var bPoint: TimeInterval?

    init(aPoint: TimeInterval? = nil, bPoint: TimeInterval? = nil) {
        if let aPoint, aPoint.isFinite, aPoint >= 0 {
            self.aPoint = aPoint
        }
        if let aPoint = self.aPoint, let bPoint, bPoint.isFinite, bPoint > aPoint {
            self.bPoint = bPoint
        }
    }

    /// 打 A 点：非有限 / 负数忽略；A 点移到旧 B 点之后时旧 B 作废（避免留下非法区间）。
    mutating func markA(_ time: TimeInterval) {
        guard time.isFinite, time >= 0 else { return }
        aPoint = time
        if let b = bPoint, !(b > time) {
            bPoint = nil
        }
    }

    /// 打 B 点：必须有 A 点且 B > A，非法返回 false 且**不改动现状**。
    @discardableResult
    mutating func markB(_ time: TimeInterval) -> Bool {
        guard let a = aPoint, time.isFinite, time > a else { return false }
        bPoint = time
        return true
    }

    /// 清除 A/B 点（区间随之为 nil）。
    mutating func clear() {
        aPoint = nil
        bPoint = nil
    }

    /// 两个点都合法时才是完整区间。
    var interval: MacABInterval? {
        guard let a = aPoint, let b = bPoint, b > a else { return nil }
        return MacABInterval(start: a, end: b)
    }

    /// 当前播放位置能否作为 B 点（按钮禁用态直接读它）。
    func canMarkB(at time: TimeInterval) -> Bool {
        guard let a = aPoint else { return false }
        return time.isFinite && time > a
    }
}
