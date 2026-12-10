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

    /// 拖拽改值：只有「自定义 10 段」的 1 kHz 滑杆可拖（真实编辑器也是拖动实时生效）
    func dragChanged(at start: CGPoint, to point: CGPoint) {
        guard hasInteracted, kind == .eqSettings, step == 4, pushFrom == nil else { return }
        let row = GuideDemoSettingsMetrics.eqGainSliderRow
        guard row.contains(start) else { return }
        let ratio = min(1, max(0, (point.x - row.minX) / row.width))
        let range = GuideDemoSettingsMetrics.eqGainRange
        let raw = range.lowerBound + Double(ratio) * (range.upperBound - range.lowerBound)
        eqGain1k = (raw * 2).rounded() / 2
    }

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
            switch step {
            case 0:
                if GuideDemoSettingsMetrics.importButton.contains(point) { go(to: 1) }
            case 1:
                // 处理完：点一下即看结果 toast（自动演示会自己走到这一步）
                go(to: 2)
            default:
                break
            }
        default:
            break
        }
    }

    private func tapSmartLibrary(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoLibraryMetrics.homeRow(2).contains(point) { go(to: 1) }
        case 1:
            if let index = GuideDemoLibraryMetrics.smartCardIndex(at: point) {
                smartSelection = index
                go(to: 2)
            }
        default:
            break
        }
    }

    private func tapSyncPairing(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoSettingsRootMetrics.row(2).contains(point) { go(to: 1) }
        case 1:
            if GuideDemoSyncMetrics.addHostRow.contains(point) { go(to: 2) }
        case 2:
            if GuideDemoSyncMetrics.addHostOption(0).contains(point) { go(to: 3) }
        case 3:
            // 扫到了
            go(to: 4)
        case 4:
            if GuideDemoSyncMetrics.confirmButton.contains(point) { go(to: 5) }
        case 5:
            // Mac 批准了
            go(to: 6)
        default:
            break
        }
    }

    private func tapSyncResult(at point: CGPoint) {
        switch step {
        case 0:
            // 点「数据」区任何位置（导航栏以下）即滚过去
            if point.y > GuideDemoUI.navHeight { go(to: 1) }
        case 1, 2, 3:
            if let index = GuideDemoSyncMetrics.dataRowIndex(at: point, scroll: syncScroll) {
                expandedGap = index == expandedGap ? nil : index
            }
        default:
            break
        }
    }

    private func tapEQ(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoSettingsRootMetrics.row(1).contains(point) { go(to: 1) }
        case 1:
            if GuideDemoSettingsMetrics.eqEntryRow.contains(point) { go(to: 2) }
        case 2:
            if GuideDemoSettingsMetrics.eqToggleRow.contains(point) {
                eqEnabled.toggle()
                return
            }
            if let index = GuideDemoSettingsMetrics.eqChipIndex(at: point) {
                if index == GuideDemoSettingsMetrics.eqCustomChip {
                    go(to: 4)
                } else {
                    eqPreset = GuideDemoSettingsMetrics.eqPresets[index].key
                    go(to: 3)
                }
            }
        case 3:
            if GuideDemoSettingsMetrics.eqToggleRow.contains(point) {
                eqEnabled.toggle()
                return
            }
            if GuideDemoSettingsMetrics.eqChipIndex(at: point) == GuideDemoSettingsMetrics.eqCustomChip {
                go(to: 4)
            }
        case 4:
            if GuideDemoSettingsMetrics.eqSheetDone.contains(point) { back() }
        default:
            break
        }
    }

    private func tapAppearance(at point: CGPoint) {
        switch step {
        case 0:
            if GuideDemoSettingsRootMetrics.row(0).contains(point) { go(to: 1) }
        default:
            if GuideDemoSettingsMetrics.darkToggleRow.contains(point) {
                dark.toggle()
                let target = dark ? 2 : 3
                if step != target { go(to: target) }
            }
        }
    }

    // MARK: 进入某一步时的状态（自动与手动共用）

    private func applyEffects(_ target: Int) {
        switch kind {
        case .syncResult:
            if target == 1 {
                expandedGap = nil
                animateScroll(to: GuideDemoSyncMetrics.scrolledOffset)
                animateCounts()
            } else if target == 3 {
                expandedGap = 4
            }
        case .eqSettings:
            switch target {
            case 2:
                eqEnabled = false
                eqPreset = nil
                eqGain1k = 0
            case 3:
                eqEnabled = true
                if eqPreset == nil { eqPreset = "rock" }
            case 4:
                eqEnabled = true
                eqPreset = "custom"
                animateGain(to: 6)
            default:
                break
            }
        case .appearance:
            dark = target == 2
        case .importFiles:
            processing = target >= 1
            if target == 2 {
                showToast(
                    DemoToast(
                        text: "import_result_added_one".localized,
                        icon: "plus.circle.fill",
                        isSuccess: true
                    ),
                    duration: 1.2
                )
            }
        default:
            break
        }
    }

    // MARK: 数值动画（Text 内容 / Path 不参与 SwiftUI 插值，这里按帧推进）

    private func animateCounts() {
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

    private func animateScroll(to target: CGFloat) {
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

    private func animateGain(to target: Double) {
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

    private func showToast(_ value: DemoToast, duration: Double) {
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
