//
//  GuideDemoFlow.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS「设置类」演示的共用步骤机；Mac 设置页不含帮助目录）
//
//  第一批的 DemoPhoneSandbox 只演播放页；本文件是第二类屏幕族的步骤机：
//  设置 / 媒体库 / 歌单 / 同步页共用一台 200×434 手机。
//  统一协议（与第一批一致）：自动演示 = 做动作 → 停住看结果 → 退回起点 → 浮出「试一下」；
//  用户一碰永久交权（不再自动播）。Reduce Motion 直接落起点。
//  页面推入由 push（0…1）驱动：旧页左移 0.3 倍、新页整幅从右侧滑入，不用 NavigationStack。
//  外壳 / 尺寸 / 点按几何见 GuideDemoChrome 与各屏幕族的 Metrics（绘制与点按同一份常量）。
//  按目标页族分片：GuideDemoFlow+Library / +Settings / +Sync 放各族的点按判定与进入步骤副作用；
//  页面渲染在 GuideDemoLibraryScreens / SettingsScreens / SyncScreens。本文件只管步骤机与分派。
//

import SwiftUI

// MARK: - 屏幕族

extension GuideDemoKind {
    /// 第二类屏幕族（设置 / 媒体库 / 歌单 / 同步）：走 GuideDemoFlowView，不走播放页沙盒
    var isFlowScreen: Bool {
        switch self {
        case .smartLibrary, .syncPairing, .syncResult, .eqSettings, .appearance, .importFiles:
            return true
        default:
            return false
        }
    }

    /// 自动演示每步停留（秒）：总时长（含 0.3s 起手）控制在 4.5–6.5s
    var flowDwells: [TimeInterval] {
        switch self {
        case .smartLibrary: return [1.1, 1.4, 1.9]
        case .syncPairing: return [0.75, 0.75, 0.8, 0.85, 0.85, 0.95, 1.0]
        case .syncResult: return [1.0, 1.5, 1.1, 1.3, 1.1]
        case .eqSettings: return [0.9, 0.9, 1.1, 1.3, 1.5]
        case .appearance: return [1.0, 1.0, 1.6, 1.0]
        case .importFiles: return [1.2, 1.6, 1.8]
        default: return []
        }
    }

    var flowStepCount: Int { flowDwells.count }
}

// MARK: - 演示数据（示例内容，不进本地化目录，同 DemoSong）

/// 被配对的 Mac 名称（示例数据；真实值来自握手）
let guideDemoPeerName = "MacBook Pro"
/// 本机展示名（示例数据）
let guideDemoLocalName = "iPhone"
/// 设备 ID 的短样式（示例数据）
let guideDemoShortID = "A1B2C3D"
/// 等宽设备 ID 块（8 组 × 7 字符，示例数据）
let guideDemoDeviceID = "A1B2C3D-E4F5G6H-J7K8L9M-N0P1Q2R-S3T4U5V-W6X7Y8Z-A9B0C1D-E2F3G4H"

// MARK: - 轻提示

struct DemoToast: Equatable {
    let text: String
    let icon: String
    /// 成功 = 绿（导入结果）；其余 = 蓝（信息）
    let isSuccess: Bool
}

// MARK: - 步骤机

@MainActor
@Observable
final class GuideDemoFlow {
    let kind: GuideDemoKind
    /// 设置族演示的画布命中表：视图登记真组件 frame、外壳按同一坐标判定。
    /// 每份流程各持一份（按参数下发，视图层不直连单例）。
    let settingsHits = GuideDemoSettingsHitMap()

    // 协议字段
    var step = 0
    /// 页面推入进度 0…1（0 = 空闲；进行中 pushFrom 指向旧页）
    var push: Double = 0
    var toast: DemoToast?
    var busy = false
    var showHint = false
    var hasInteracted = false

    // 各演示的可见状态（视图只读）
    var dark = false
    var eqEnabled = false
    var eqPreset: String?
    var eqGain1k: Double = 0
    var syncScroll: CGFloat = 0
    var counts: [Int] = [0, 0, 0, 0]
    var expandedGap: Int?
    var smartSelection = 0
    var libraryVisible = false
    var processing = false

    @ObservationIgnored private(set) var pushFrom: Int?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var suppressTap = false
    @ObservationIgnored private var prefersReducedMotion = false
    @ObservationIgnored private var introTask: Task<Void, Never>?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var countsTask: Task<Void, Never>?
    @ObservationIgnored private var scrollTask: Task<Void, Never>?
    @ObservationIgnored private var gainTask: Task<Void, Never>?

    init(kind: GuideDemoKind) {
        self.kind = kind
    }

    var pageCount: Int { kind.flowStepCount }

    // MARK: 自动演示

    func begin(reduceMotion: Bool) {
        guard !started else { return }
        started = true
        prefersReducedMotion = reduceMotion
        if reduceMotion {
            resetToStart()
            showHint = true
            return
        }
        introTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled, !hasInteracted else { return }
            let dwells = kind.flowDwells
            for (index, dwell) in dwells.enumerated() {
                try? await Task.sleep(for: .seconds(dwell))
                guard !Task.isCancelled, !hasInteracted else { return }
                if index < dwells.count - 1 {
                    go(to: index + 1)
                } else {
                    resetToStart()
                    withAnimation(.easeOut(duration: 0.2)) { showHint = true }
                }
            }
        }
    }

    /// 任何触摸：取消自动演示；若已离开起点则本次点按只用于交权（不触发页面动作）
    func touch() {
        guard !hasInteracted else { return }
        hasInteracted = true
        suppressTap = step != 0 || pushFrom != nil || toast != nil
        introTask?.cancel()
        introTask = nil
        showHint = false
        resetToStart()
    }

    private func resetToStart() {
        cancelMotion()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            step = 0
            push = 0
            pushFrom = nil
            busy = false
            toast = nil
            dark = false
            eqEnabled = false
            eqPreset = nil
            eqGain1k = 0
            syncScroll = 0
            counts = [0, 0, 0, 0]
            expandedGap = nil
            smartSelection = 0
            libraryVisible = false
            processing = false
        }
    }

    private func cancelMotion() {
        transitionTask?.cancel()
        transitionTask = nil
        toastTask?.cancel()
        toastTask = nil
        countsTask?.cancel()
        countsTask = nil
        scrollTask?.cancel()
        scrollTask = nil
        gainTask?.cancel()
        gainTask = nil
    }

    // MARK: 页面推进 / 返回

    func go(to target: Int) {
        guard target >= 0, target < pageCount, target != step, pushFrom == nil else { return }
        pushFrom = step
        step = target
        push = 0
        busy = true
        applyEffects(target)
        withAnimation(prefersReducedMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) {
            push = 1
        }
        transitionTask?.cancel()
        transitionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pushFrom = nil
                push = 0
                busy = false
            }
        }
    }

    func back() {
        guard pushFrom == nil, step > 0 else { return }
        go(to: step - 1)
    }

    // MARK: 点按

    func tap(at point: CGPoint) {
        if suppressTap {
            suppressTap = false
            return
        }
        guard pushFrom == nil else { return }
        if step > 0, GuideDemoChrome.backRect.contains(point) {
            back()
            return
        }
        switch kind {
        case .smartLibrary:
            tapSmartLibrary(at: point)
        case .syncPairing:
            tapSyncPairing(at: point)
        case .syncResult:
            tapSyncResult(at: point)
        case .eqSettings:
            tapEQ(at: point)
        case .appearance:
            tapAppearance(at: point)
        case .importFiles:
            tapImportFiles(at: point)
        default:
            break
        }
    }

    // MARK: 进入某一步时的状态（自动与手动共用）

    private func applyEffects(_ target: Int) {
        switch kind {
        case .syncResult:
            applySyncEffects(target)
        case .eqSettings:
            applyEQEffects(target)
        case .appearance:
            applyAppearanceEffects(target)
        case .importFiles:
            applyLibraryEffects(target)
        default:
            break
        }
    }

    // MARK: 数值动画（Text 内容 / Path 不参与 SwiftUI 插值，这里按帧推进）

    /// 分片：跨文件可见（原 private；同步分片引用）
    func animateCounts() {
        countsTask?.cancel()
        counts = [0, 0, 0, 0]
        let targets = [12, 3, 8, 0]
        let frameCount = 12
        countsTask = Task { [weak self] in
            for index in 1 ... frameCount {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                let factor = Double(index) / Double(frameCount)
                counts = targets.map { Int((Double($0) * factor).rounded()) }
            }
        }
    }

    /// 分片：跨文件可见（原 private；同步分片引用）
    func animateScroll(to target: CGFloat) {
        scrollTask?.cancel()
        syncScroll = 0
        let frameCount = 14
        scrollTask = Task { [weak self] in
            for index in 1 ... frameCount {
                try? await Task.sleep(for: .milliseconds(36))
                guard let self, !Task.isCancelled else { return }
                syncScroll = target * CGFloat(index) / CGFloat(frameCount)
            }
        }
    }

    /// 分片：跨文件可见（原 private；设置分片引用）
    func animateGain(to target: Double) {
        gainTask?.cancel()
        eqGain1k = 0
        let frameCount = 16
        gainTask = Task { [weak self] in
            for index in 1 ... frameCount {
                try? await Task.sleep(for: .milliseconds(45))
                guard let self, !Task.isCancelled else { return }
                eqGain1k = target * Double(index) / Double(frameCount)
            }
        }
    }

    /// 分片：跨文件可见（原 private；媒体库分片引用）
    func showToast(_ value: DemoToast, duration: Double) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toast = value }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { toast = nil }
        }
    }
}

// MARK: - 演示视图（页面栈 + 手势 + 试一下）

struct GuideDemoFlowView: View {
    let kind: GuideDemoKind
    let accentColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flow: GuideDemoFlow

    init(kind: GuideDemoKind, accentColor: Color) {
        self.kind = kind
        self.accentColor = accentColor
        _flow = State(initialValue: GuideDemoFlow(kind: kind))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            DemoPhoneShell { pageStack }
            if flow.showHint {
                DemoHintPill()
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .contentShape(Rectangle())
        .gesture(drag)
        .animation(.easeOut(duration: 0.24), value: flow.showHint)
        .task { flow.begin(reduceMotion: reduceMotion) }
    }

    // MARK: 页面栈

    private var pageStack: some View {
        ZStack {
            GuideDemoPalette.light.background
            ForEach(pageIndices, id: \.self) { index in
                page(index)
                    .offset(x: offset(index))
                    .zIndex(zIndex(index))
                    .allowsHitTesting(index == flow.step && flow.pushFrom == nil)
            }
        }
        .clipped()
    }

    private var pageIndices: [Int] {
        var indices = Set([flow.step - 1, flow.step, flow.step + 1])
        if let from = flow.pushFrom {
            indices.insert(from)
        }
        return indices.filter { $0 >= 0 && $0 < flow.pageCount }.sorted()
    }

    @ViewBuilder
    private func page(_ index: Int) -> some View {
        switch kind {
        case .smartLibrary:
            GuideDemoLibraryPage(flow: flow, step: index, accentColor: accentColor)
        case .syncPairing:
            GuideDemoSyncPairingPage(flow: flow, step: index, accentColor: accentColor)
        case .syncResult:
            GuideDemoSyncResultPage(flow: flow, step: index, accentColor: accentColor)
        case .eqSettings:
            GuideDemoEQPage(flow: flow, step: index, accentColor: accentColor)
        case .appearance:
            GuideDemoAppearancePage(flow: flow, step: index, accentColor: accentColor)
        case .importFiles:
            GuideDemoImportPage(flow: flow, step: index, accentColor: accentColor)
        default:
            Color.clear
        }
    }

    /// 推入位移：旧页左移 0.3 倍；新页整幅滑入（返回时反向）
    private func offset(_ index: Int) -> CGFloat {
        let width = DemoPhoneMetrics.width
        if let from = flow.pushFrom {
            let forward = flow.step > from
            let progress = CGFloat(flow.push)
            if index == flow.step {
                return forward ? width * (1 - progress) : -width * 0.3 * (1 - progress)
            }
            if index == from {
                return forward ? -width * 0.3 * progress : width * progress
            }
        }
        if index == flow.step { return 0 }
        return index < flow.step ? -width * 0.3 : width
    }

    private func zIndex(_ index: Int) -> Double {
        if let from = flow.pushFrom {
            let forward = flow.step > from
            if forward {
                return index == flow.step ? 2 : (index == from ? 1 : 0)
            }
            return index == from ? 2 : (index == flow.step ? 1 : 0)
        }
        return index == flow.step ? 2 : 0
    }

    // MARK: 手势

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                flow.touch()
                flow.dragChanged(at: value.startLocation, to: value.location)
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if dx * dx + dy * dy <= 100 {
                    flow.tap(at: value.startLocation)
                } else if dx > DemoPhoneMetrics.swipeThreshold, abs(dx) > abs(dy) {
                    flow.back()
                }
            }
    }
}
