//
//  ActionFeedback.swift
//  TingFi
//
//  「用户点了按钮」的即时反馈**唯一入口**（2026-10-12 新增；2026-12-08 批 5 扩展为通用反馈）：
//    · `ActionFeedbackCenter` —— `@Observable` 反馈中心：轻震 + 顶部提示条状态，
//      成功约 2s / 失败约 3s 自动隐藏；
//    · `.actionFeedbackToast()` —— 顶部居中提示条的**唯一呈现点**（iOS 根视图挂一次；
//      搜索页 / 歌单选择 sheet 复用同一个修饰器，**不得各写一份 overlay**）。
//
//  语义边界：
//    · 曲目行滑动操作 `didPlayNext()` / `didAddToQueue()` 文案与行为保持不变（既有调用点不动）；
//    · 通用动作结果走 `didSucceed(_:)` / `didFail(_:)`（成功=对勾+强调色，失败=警告+红色）；
//    · 曲库**同步**结果 toast（`LibraryView+SyncFeedback.swift` 的 `presentToast`）语义不同，
//      本文件**不改、不合并**（同类语义，未来可统一）。
//
//  注入：经 iOS 组合根（`TingFiApp` 的 `WindowGroup` 根）`.environment(ActionFeedbackCenter.shared)`
//  注入；视图层**不得直连** `.shared`（棘轮 `ViewSharedSingletonContractTests` / 装配契约
//  `EnvironmentInjectionContractTests`）。
//
// target: ios-only
//

import Observation
import SwiftUI
import UIKit

/// 曲目行滑动操作的动作类别（icon / 文案 / 着色由呈现层按类别映射，中心只带事实）。
enum TrackActionFeedback: Equatable {
    case playNext
    case addToQueue
}

/// 通用动作结果的语气（成功 / 失败）。图标与着色由呈现层映射。
enum ActionFeedbackTone: Equatable {
    case success
    case failure
}

/// 顶部提示条的**当前条目**（中心只带事实，图标 / 着色 / 文案由呈现层映射）。
enum ActionFeedbackItem: Equatable {
    /// 曲目行滑动操作（语义与文案沿用既有实现）。
    case trackAction(TrackActionFeedback)
    /// 通用动作结果（成功 / 失败 + 已本地化文案）。
    case message(tone: ActionFeedbackTone, text: String)
}

/// 轻震的**唯一出口**（共享 helper）——别处不得裸写 `UIImpactFeedbackGenerator`。
enum ActionFeedbackHaptics {
    /// 一次轻震（主线程调用；`UIImpactFeedbackGenerator` 是 MainActor 隔离，故此处显式标注）。
    @MainActor
    static func lightImpact() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}

/// 动作反馈中心：轻震 + 顶部提示条状态。
///
/// 组合根唯一实例（`shared`），视图经 `@Environment(ActionFeedbackCenter.self)` 取。
/// 消费点只调 `didPlayNext()` / `didAddToQueue()` / `didSucceed(_:)` / `didFail(_:)`，
/// 不直接摆弄状态。
@MainActor
@Observable
final class ActionFeedbackCenter {
    /// 组合根唯一实例。视图层不得直连（与其余 `@Observable` store 同一条棘轮纪律）。
    static let shared = ActionFeedbackCenter()

    /// 当前要展示的反馈（`nil` = 不显示）。视图的 `.actionFeedbackToast()` 按属性追踪它。
    private(set) var active: ActionFeedbackItem?

    /// 自动隐藏计时（连续操作时**重置**，避免上一轮的隐藏盖住新一轮）。
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// 成功 / 失败各自停留时长（测试注入短时长，避免真等 2/3 秒）。
    private let successHideNanoseconds: UInt64
    private let failureHideNanoseconds: UInt64

    init(
        successHideNanoseconds: UInt64 = 2_000_000_000,
        failureHideNanoseconds: UInt64 = 3_000_000_000
    ) {
        self.successHideNanoseconds = successHideNanoseconds
        self.failureHideNanoseconds = failureHideNanoseconds
    }

    /// 「设为下一首」滑动完成。
    func didPlayNext() {
        show(.trackAction(.playNext), hideAfter: successHideNanoseconds)
    }

    /// 「加入播放队列」滑动完成。
    func didAddToQueue() {
        show(.trackAction(.addToQueue), hideAfter: successHideNanoseconds)
    }

    /// 通用动作成功（文案须已本地化；停留约 2s）。
    func didSucceed(_ message: String) {
        show(.message(tone: .success, text: message), hideAfter: successHideNanoseconds)
    }

    /// 通用动作失败（人话原因，文案须已本地化；停留约 3s）。
    func didFail(_ message: String) {
        show(.message(tone: .failure, text: message), hideAfter: failureHideNanoseconds)
    }

    /// 唯一落点：轻震 + 置状态 + 到点隐藏（重置上一轮计时）。
    private func show(_ item: ActionFeedbackItem, hideAfter nanoseconds: UInt64) {
        ActionFeedbackHaptics.lightImpact()
        active = item
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.active = nil
        }
    }
}

/// 顶部提示条的**唯一呈现点**（iOS 根视图挂一次；sheet 根复用同一个修饰器）。
struct ActionFeedbackToastModifier: ViewModifier {
    @Environment(ActionFeedbackCenter.self) private var center
    @Environment(\.appAccentColor) private var accentColor

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let item = center.active {
                ActionFeedbackToastContent(item: item, accentColor: accentColor)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: center.active)
    }
}

/// 顶部居中提示条本体（风格与既有一致：material 背景 + 圆角 + 图标 + 文案）。
/// 2026-12-11 由 private 提升为 internal：帮助页「导入文件」演示必须复用同一条 toast，
/// 不能再手绘（Modifier 与演示画布调用同一份）。
struct ActionFeedbackToastContent: View {
    let item: ActionFeedbackItem
    let accentColor: Color

    var body: some View {
        HStack(spacing: DesignTokens.space8) {
            Image(systemName: item.systemImage)
                .foregroundStyle(item.tintColor(accent: accentColor))
                .font(.system(size: DesignTokens.font16, weight: .medium))
            Text(item.message)
                .font(.system(size: DesignTokens.font14, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, DesignTokens.space16)
        .padding(.vertical, DesignTokens.space12)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.radius12)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.2), radius: 12, x: 0, y: 6)
        )
        .padding(.top, DesignTokens.space8)
        .safeAreaPadding(.top)
    }
}

private extension ActionFeedbackItem {
    /// 图标：滑动操作与旧实现一致；成功 = 对勾，失败 = 警告三角。
    var systemImage: String {
        switch self {
        case .trackAction(let action):
            return action.systemImage
        case .message(tone: .success, text: _):
            return "checkmark.circle.fill"
        case .message(tone: .failure, text: _):
            return "exclamationmark.triangle.fill"
        }
    }

    /// 着色：滑动操作与旧实现一致；成功 = 强调色，失败 = 红色。
    func tintColor(accent: Color) -> Color {
        switch self {
        case .trackAction(let action):
            return action.tintColor(accent: accent)
        case .message(tone: .success, text: _):
            return accent
        case .message(tone: .failure, text: _):
            return .red
        }
    }

    /// 文案（本地化唯一入口 `Localized` / `"key".localized`，禁硬编码）。
    var message: String {
        switch self {
        case .trackAction(let action):
            return action.message
        case .message(tone: _, text: let text):
            return text
        }
    }
}

private extension TrackActionFeedback {
    /// 与三处滑动标签的图标保持一致。
    var systemImage: String {
        switch self {
        case .playNext: return "text.line.first.and.arrowtriangle.forward"
        case .addToQueue: return "text.append"
        }
    }

    /// 图标着色（与滑动按钮 tint 一致：设为下一首 = 强调色，加入队列 = 蓝）。
    func tintColor(accent: Color) -> Color {
        switch self {
        case .playNext: return accent
        case .addToQueue: return .blue
        }
    }

    /// 文案（本地化唯一入口 `Localized`，禁硬编码）。
    var message: String {
        switch self {
        case .playNext: return Localized.toastPlayNext
        case .addToQueue: return Localized.toastAddedToQueue
        }
    }
}

extension View {
    /// 挂载顶部操作提示条（**唯一实现**：iOS 根视图挂一次；搜索页 / 歌单选择 sheet 复用同一个修饰器）。
    func actionFeedbackToast() -> some View {
        modifier(ActionFeedbackToastModifier())
    }
}
