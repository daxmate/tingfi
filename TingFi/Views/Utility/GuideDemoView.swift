//
//  GuideDemoView.swift
//  TingFi
//
// target: ios-only（帮助详情页 iOS 手势演示；Mac 设置页不含帮助目录）
//
//  帮助详情页的手势演示：**没有底板**（旧版黑色圆角卡已去掉，用户 2026-12-10 拍板），
//  只有一台 200×434 的竖屏「手机」浮在帮助页背景上，演示本身**可以操作**。
//  进场自动把本条手势演一遍（DemoPhoneMetrics.introDuration = 4.4s，一次性），
//  时间轴是「起点 → 动作 → 停住看结果 → 退回起点」；演完把沙盒复位到起点并浮出「试一下」，
//  用户从这里能自己做出同一条手势（旧实现停在结果态，用户拿不到可操作起点）。
//  用户一碰即交权，不再自动播。
//
//  手势取舍：卡片内用 .gesture（不是 simultaneousGesture）——拖拽全部归演示，
//  卡片外仍可正常滚动帮助页。因此「下滑关闭播放页」在卡片内任意位置都认，
//  不再要求从顶部抓手起手；代价是卡片区域内不能靠拖动滚页面（200×434 的卡本来也不需要）。
//  演示与真实播放无耦合：不驱动 PlayerEngine / KaraokeController。
//

import SwiftUI

struct GuideDemoView: View {
    let kind: GuideDemoKind
    let accentColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var demo: GuideDemoState

    init(kind: GuideDemoKind, accentColor: Color) {
        self.kind = kind
        self.accentColor = accentColor
        _demo = State(initialValue: GuideDemoState(kind: kind))
    }

    var body: some View {
        Group {
            if kind.isFlowScreen {
                // 第二类屏幕族（设置 / 媒体库 / 歌单 / 同步）：自带步骤机与页面栈
                GuideDemoFlowView(kind: kind, accentColor: accentColor)
            } else {
                phone
            }
        }
        .padding(DesignTokens.space12)
        .frame(maxWidth: .infinity)
        .frame(height: 466)
        // 无底板：演示直接浮在帮助页背景上（旧版黑卡 + 描边太抢眼，用户 2026-12-10 拍板去掉）
        // 演示是装饰性辅助：语义由详情文案承担，VoiceOver 不逐帧朗读
        .accessibilityHidden(true)
        .task { demo.beginIntro(reduceMotion: reduceMotion) }
    }

    // MARK: - 手机外壳

    private var phone: some View {
        ZStack(alignment: .bottom) {
            sandbox
                .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
                .background(Color(hex: "08080C"))
                .clipShape(RoundedRectangle(cornerRadius: DemoPhoneMetrics.corner))
                .overlay {
                    RoundedRectangle(cornerRadius: DemoPhoneMetrics.corner)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.55), radius: 24, y: 14)

            if demo.showHint, kind != .none {
                hint
            }
        }
        .frame(width: DemoPhoneMetrics.width, height: DemoPhoneMetrics.height)
        .contentShape(Rectangle())
        // 手势挂在稳定的外壳上：自动演示 → 真实沙盒切换时手势不会中断
        .gesture(phoneGesture)
        .animation(.easeOut(duration: 0.24), value: demo.showHint)
    }

    @ViewBuilder private var sandbox: some View {
        if kind == .none {
            staticNote
        } else if !demo.hasInteracted, demo.introPhase < 1 {
            TimelineView(.animation) { context in
                GuideDemoIntroScene(kind: kind, phase: phase(at: context.date), accentColor: accentColor)
            }
        } else {
            DemoPhoneSandbox(demo: demo, accentColor: accentColor)
        }
    }

    /// 「试一下」提示：只在自动演示结束、用户还没操作过时出现
    private var hint: some View {
        Text(Localized.guideDemoTryIt)
            .font(.system(size: DemoPhoneMetrics.hintFont, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, DesignTokens.space10)
            .padding(.vertical, DesignTokens.space2)
            .background(.white.opacity(0.14), in: Capsule())
            .padding(.bottom, DesignTokens.space2)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    /// 无手势可演示：静态图标 + 一句说明（不假装有动画）
    private var staticNote: some View {
        VStack(spacing: DesignTokens.space8) {
            Image(systemName: "info.circle")
                .font(.system(size: DesignTokens.font22, weight: .regular))
                .foregroundStyle(.white.opacity(0.7))
            Text(Localized.guideDemoStaticNote)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, DesignTokens.space16)
    }

    // MARK: - 手势

    private var phoneGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in demo.touch() }
            .onEnded { value in handle(value) }
    }

    private func handle(_ value: DragGesture.Value) {
        let dx = value.translation.width
        let dy = value.translation.height
        // 位移 < 10pt 视为点按
        guard dx * dx + dy * dy > 100 else {
            demo.tap(at: value.startLocation, reduceMotion: reduceMotion)
            return
        }
        if abs(dx) > DemoPhoneMetrics.swipeThreshold, abs(dx) > abs(dy) * 1.15 {
            demo.swipe(horizontal: dx < 0 ? -1 : 1, from: value.startLocation, reduceMotion: reduceMotion)
            return
        }
        // 垂直阈值与下拉判定共用 swipeThreshold（36pt），上下滑对称
        guard abs(dy) > DemoPhoneMetrics.swipeThreshold, abs(dy) > abs(dx) * 1.15 else { return }
        if dy < 0 {
            demo.swipeUp(from: value.startLocation)
        } else {
            demo.swipeDown(from: value.startLocation, reduceMotion: reduceMotion)
        }
    }

    private func phase(at date: Date) -> Double {
        let elapsed = date.timeIntervalSince(demo.introStart)
        return min(1, max(0, elapsed / DemoPhoneMetrics.introDuration))
    }
}

// MARK: - 可交互沙盒

/// 真实状态下的沙盒：播放页 + 三个覆盖层（歌词 / 搜索 / 跟唱），全部读 GuideDemoState
struct DemoPhoneSandbox: View {
    let demo: GuideDemoState
    let accentColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // 播放卡底下先铺媒体库首页：下拉收起时露出来，而不是只剩一层封面毛玻璃
            if demo.mode == .player {
                DemoLibraryHome(dismiss: demo.dismiss, accentColor: accentColor)
            }

            DemoPhoneBackdropPair(song: demo.song, incoming: demo.incomingSong, slide: demo.coverSlide)
                .opacity(demo.mode == .player ? 1 - demo.dismiss : 1)

            if demo.mode == .player {
                DemoPlayerCard(
                    song: demo.song,
                    incoming: demo.incomingSong,
                    slide: demo.coverSlide,
                    panel: demo.panelOpen ? 1 : 0,
                    orderMode: demo.orderMode,
                    panelPressed: demo.panelPressed,
                    accentColor: accentColor
                )
                .opacity(1 - demo.dismiss)
                .scaleEffect(1 - 0.015 * CGFloat(demo.dismiss))
                .offset(y: CGFloat(demo.dismiss) * DemoPhoneMetrics.height * 0.3)

                if demo.dismiss > 0 {
                    DemoMiniPlayerLayer(
                        song: demo.song,
                        accentColor: accentColor,
                        dismiss: demo.dismiss
                    )
                }
            }

            if demo.mode == .lyrics {
                DemoPhoneLyrics(song: demo.song, progress: 1)
                    .transition(.opacity)
            }

            if demo.mode == .search {
                DemoPhoneSearch(
                    song: demo.song,
                    typed: demo.searchTyped,
                    appear: demo.searchAppear,
                    accentColor: accentColor
                )
                .transition(.opacity)
            }

            if demo.mode == .karaoke {
                DemoKaraokeLayer(
                    snapshot: demo.karaokeSnapshot,
                    accentColor: accentColor,
                    lyrics: demo.song.lyricLines
                )
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: demo.mode)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: demo.panelOpen)
    }
}
