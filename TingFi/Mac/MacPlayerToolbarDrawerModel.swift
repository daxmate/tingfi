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

/// 收起态可固定的控件（顺序即设置书写顺序：收藏 → 队列 → 音量）。
/// 落位见 `MacToolbarCollapsedLayout.placement`：音量在行最左，收藏 / 队列在行右。
enum MacToolbarPinnedControl: String, CaseIterable, Sendable {
    case favorite
    case queue
    case volume
}

/// 折叠容器可见性口径。
enum MacToolbarDrawerVisibility {
    /// 收起态固定显示的控件（顺序固定，与设置开关的书写顺序一致）。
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

// MARK: - 收起态固定项的落位（2026-12-09 三排对齐 + 音量移到最左）

/// 收起态 transport 行两侧的固定项落位（纯值类型，可单测）。
///
/// 2026-12-09 用户拍板：音量移到这一行的**最左边**（与进度条 0:00 左缘一条线），
/// 收藏 / 队列 / 箭头仍在右侧，transport 仍居中。
struct MacToolbarCollapsedPlacement: Equatable, Sendable {
    /// 行最左：只有音量（未 pin 音量时为空）。
    var leading: [MacToolbarPinnedControl]
    /// 行右侧（chevron 左边）：收藏 / 队列（保留入参顺序）。
    var trailing: [MacToolbarPinnedControl]

    static let empty = MacToolbarCollapsedPlacement(leading: [], trailing: [])
}

/// 收起态 transport 行两侧固定项的取舍口径（纯函数，可单测）。
///
/// 三排统一到 420 内容宽后，居中 transport 两侧各约 `(420 - 136) / 2 = 142pt`。
/// 两侧**各自独立**判定空间，互不占用对方额度：
/// - 左侧只放音量（喇叭 16 + 8 间距 + 滑杆上限 64 ≈ 92pt，见 `volumeItemWidth`）；
/// - 右侧放收藏 / 队列图标 + chevron，图标组放不下时整组隐藏、只留 chevron（与旧行为一致）。
///
/// 两侧同时显示时再按实测更宽的 transport 做一次防重叠：先丢右组图标，再丢音量
/// （音量在展开工具栏里仍有完整控件，最后一档牺牲它符合「优先保留图标项」旧口径）。
enum MacToolbarCollapsedLayout {
    /// 居中 transport 三键的估算占宽：22（⏮）+ 44（⏸/▶）+ 22（⏭）+ 两处 24 间距。
    static let transportCoreWidth: CGFloat = 136
    /// 居中 transport 的视觉占宽（同一组按钮含 hit 内边距，实测约 152）；
    /// 只用于两侧同时显示时的防重叠余量，不参与单侧额度计算。
    static let transportLayoutWidth: CGFloat = 152
    /// 图标项（收藏 / 队列）占宽：16pt 图标 + 按钮内容区
    static let iconItemWidth: CGFloat = 22
    /// 音量项占宽：16 喇叭 + 8 间距 + 滑杆上限 64 ≈ 92（2026-12-09 收起态实测口径；
    /// 旧值 68 按最小滑杆 44 估算，420 宽下会把整项误判为放不下）。
    static let volumeItemWidth: CGFloat = 92
    /// 展开 / 收起箭头占宽（MacToolbarChevron 的 22×22）
    static let chevronWidth: CGFloat = 22
    /// 收起态固定项间距（transport 行用 space12）
    static let itemSpacing: CGFloat = 12

    /// 按内容宽度算出收起态两侧各自可显示的固定项。
    ///
    /// - Parameters:
    ///   - controls: 设置决定的全量固定项（顺序：收藏 → 队列 → 音量）。
    ///   - contentWidth: 三排统一内容宽度（`MacPlayerMetrics.contentWidth(availableWidth:)`）。
    /// - Returns: 两侧落位；非有限宽度时保守处理——左侧空、右侧保留图标项（沿用旧语义）。
    static func placement(
        _ controls: [MacToolbarPinnedControl],
        contentWidth: CGFloat
    ) -> MacToolbarCollapsedPlacement {
        let iconControls = controls.filter { $0 != .volume }
        guard contentWidth.isFinite, contentWidth > 0 else {
            return MacToolbarCollapsedPlacement(leading: [], trailing: iconControls)
        }

        // 居中 transport 单侧的可用宽度：左缘到 transport 左缘 / transport 右缘到右缘
        let sideWidth = max((contentWidth - transportCoreWidth) / 2, 0)

        var leading: [MacToolbarPinnedControl] = []
        if controls.contains(.volume), volumeItemWidth <= sideWidth {
            leading = [.volume]
        }

        var trailing = iconControls
        if trailingWidth(trailing) > sideWidth {
            trailing = []
        }

        // 两侧同时显示时的防重叠：先丢右组图标，再丢音量
        if leadingWidth(leading) + transportLayoutWidth + trailingWidth(trailing) > contentWidth {
            trailing = []
        }
        if leadingWidth(leading) + transportLayoutWidth + trailingWidth(trailing) > contentWidth {
            leading = []
        }

        return MacToolbarCollapsedPlacement(leading: leading, trailing: trailing)
    }

    /// 音量侧占宽（未显示为 0）。
    private static func leadingWidth(_ controls: [MacToolbarPinnedControl]) -> CGFloat {
        controls.contains(.volume) ? volumeItemWidth : 0
    }

    /// 右侧集群占宽：图标项各占 `iconItemWidth + itemSpacing`，末尾恒有 chevron。
    private static func trailingWidth(_ controls: [MacToolbarPinnedControl]) -> CGFloat {
        CGFloat(controls.count) * (iconItemWidth + itemSpacing) + chevronWidth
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

    /// 收起态固定项（顺序由口径函数决定，不在这里再排；左右落位由布局函数决定）。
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

// MARK: - 单按钮三态（2026-12-09 用户拍板：A-B 行收成一个按钮）

/// 播放页 A-B 单按钮的三态：点击推进，第三态再点 = 清除并回空闲。
enum MacABLoopStage: Equatable, Sendable {
    /// 无 A 点：按钮显示 `AB`，点击用当前位置打 A。
    case idle
    /// 有 A 无 B：按钮显示 `B`，点击用当前位置打 B。
    case awaitingB
    /// 完整区间（循环运行中）：按钮显示 `AB`（强调色），点击清除并回空闲。
    case looping

    /// 按钮文字（SF Symbols 没有 AB 字形，只能用文字；`repeat` 不得复用）。
    var buttonText: String {
        switch self {
        case .idle, .looping: return "AB"
        case .awaitingB: return "B"
        }
    }

    /// 只有「循环中」走强调色。
    var isAccent: Bool { self == .looping }

    /// 帮助 / 无障碍文案 key（8 套 lproj 同步）。
    var helpKey: String {
        switch self {
        case .idle: return "ab_loop_button_set_a_help"
        case .awaitingB: return "ab_loop_button_set_b_help"
        case .looping: return "ab_loop_button_clear_help"
        }
    }

    /// 由草稿反推当前状态（单一实现，视图不复制判定）。
    static func resolve(_ draft: MacABLoopDraft) -> MacABLoopStage {
        if draft.interval != nil { return .looping }
        return draft.aPoint == nil ? .idle : .awaitingB
    }
}

/// 单按钮点击的推进结果（视图据此决定引擎调用 / 轻提示）。
enum MacABLoopAdvance: Equatable, Sendable {
    /// 时间不可用：什么也没发生。
    case ignored
    /// 已打 A，等 B。
    case awaitingB(TimeInterval)
    /// B <= A：保持本态，由视图出 2.5s 轻提示。
    case invalidB
    /// 区间成立：视图写引擎。
    case looping(MacABInterval)
    /// 清除并回空闲。
    case cleared
}

extension MacABLoopDraft {
    /// 三态推进（只改草稿，返回视图该做的动作）。
    mutating func advance(at time: TimeInterval) -> MacABLoopAdvance {
        switch MacABLoopStage.resolve(self) {
        case .idle:
            markA(time)
            guard let a = aPoint else { return .ignored }
            return .awaitingB(a)
        case .awaitingB:
            guard markB(time), let interval else { return .invalidB }
            return .looping(interval)
        case .looping:
            clear()
            return .cleared
        }
    }
}

// MARK: - 刻度拖动（进度条上方两根竖线）

extension MacABLoopDraft {
    /// 拖动刻度的最小间距（秒）：拖到对面时夹在对面 ± 这个值。
    static let minTickGap: TimeInterval = 0.1

    /// 拖动 A 刻度（实时预览）：不越过 B，B 存在时夹在 B - minTickGap。
    mutating func dragA(to time: TimeInterval) {
        guard time.isFinite else { return }
        var value = max(time, 0)
        if let b = bPoint {
            value = min(value, max(b - Self.minTickGap, 0))
        }
        aPoint = value
    }

    /// 拖动 B 刻度（实时预览）：不越过 A，夹在 A + minTickGap 之后。
    mutating func dragB(to time: TimeInterval) {
        guard time.isFinite, let a = aPoint else { return }
        bPoint = max(max(time, 0), a + Self.minTickGap)
    }
}

// MARK: - 刻度带几何（纯函数，可单测）

/// 进度条上方 A / B 刻度带的横坐标换算。
///
/// Slider 的可视轨道两端各内缩一个滑块半径，刻度必须落在同一段可视轨道上，
/// 否则「拖到最左」会停不到 0:00。inset 由视图传入（经验值，真机可能微调），
/// 本类型保持 Foundation-only，测试包可直接编。
enum MacABTickGeometry {
    /// 把 [0, 1] 的进度分数换算成刻度带内的 x（pt）。
    ///
    /// - Parameters:
    ///   - fraction: 进度分数，越界夹紧到 0...1
    ///   - trackWidth: 刻度带总宽（与进度条同宽）
    ///   - inset: Slider 滑块半径造成的可视轨道内缩
    /// - Returns: 刻度线中心 x；宽度/内缩非法时回 0
    static func tickX(fraction: Double, trackWidth: CGFloat, inset: CGFloat) -> CGFloat {
        guard trackWidth.isFinite, trackWidth > 0, inset.isFinite, inset >= 0 else { return 0 }
        let clamped = min(max(fraction, 0), 1)
        let usable = max(trackWidth - 2 * inset, 0)
        return inset + CGFloat(clamped) * usable
    }

    /// 拖动位置（x，pt）→ 进度分数：与 tickX 互逆，落点夹在 0...1。
    static func fraction(atX x: CGFloat, trackWidth: CGFloat, inset: CGFloat) -> Double {
        let usable = trackWidth - 2 * inset
        guard usable.isFinite, usable > 0, x.isFinite else { return 0 }
        return min(max(Double((x - inset) / usable), 0), 1)
    }

    /// 播放位置 → 进度分数（时长非法时回 0）。
    static func fraction(forTime time: TimeInterval, duration: TimeInterval) -> Double {
        guard duration.isFinite, duration > 0, time.isFinite else { return 0 }
        return min(max(time / duration, 0), 1)
    }

    /// 进度分数 → 播放位置（时长非法时回 0）。
    static func time(forFraction fraction: Double, duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite, duration > 0, fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1) * duration
    }
}
