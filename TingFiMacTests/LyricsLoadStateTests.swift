//
//  LyricsLoadStateTests.swift
//  TingFiMacTests
//
//  歌词加载态生命周期唯一状态机的确定性单测（XCTest，macOS CI job 执行）。
//  复现用户现场（2026-12-22：新安装后右栏歌词一直显示「正在加载歌词」，
//  app.log 显示 getLyrics 已返回 aligned 歌词）：守卫早退 / 切歌 / 无曲目 / 任务取消
//  任何出口都必须结束 loading —— 此前 Bool 手写在 guard 早退时把它留在 true。
//  另含形状契约：Mac / iOS / CarPlay 三个消费点都只经 LyricsLoadState，不得再手写 Bool。
//  生产实现：TingFi/Services/LyricsLoadState.swift（测试不复制判定公式）。
//

import XCTest

final class LyricsLoadStateTests: XCTestCase {
    /// 模拟播放页视图里的歌词状态（只负责接线，生命周期判定全在 LyricsLoadState）。
    private struct ScreenModel {
        var lyrics: String?
        var state = LyricsLoadState()

        var isLoading: Bool { state.isLoading }

        /// 展示曲目变化（切歌 / 占位解析 / 无曲目）。
        mutating func displayTrackChanged(to trackId: String?) -> LyricsLoadToken? {
            guard let trackId else {
                state.cancelAll()
                lyrics = nil
                return nil
            }
            return state.begin(trackId: trackId)
        }

        /// 加载任务恢复：先交还 loading（仅当前请求），再核对当前曲目写回结果。
        mutating func receive(_ result: String?, token: LyricsLoadToken, currentDisplayTrackId: String?) {
            guard state.finish(token) else { return }
            guard currentDisplayTrackId == token.trackId else { return }
            lyrics = result
        }

        /// 任务取消 / 早退：defer 交还 loading，不写回结果。
        mutating func abandon(_ token: LyricsLoadToken) {
            state.finish(token)
        }
    }

    // MARK: - 核心生命周期

    func testBeginEntersLoadingForTrack() {
        var state = LyricsLoadState()
        XCTAssertFalse(state.isLoading)
        let token = state.begin(trackId: "track-A")
        XCTAssertTrue(state.isLoading, "发起请求应进入加载态")
        XCTAssertEqual(state.loadingTrackId, "track-A")
        XCTAssertEqual(token.trackId, "track-A")
        XCTAssertTrue(state.isCurrent(token))
    }

    func testSuccessClearsLoadingAndAppliesLyrics() {
        var model = ScreenModel()
        guard let token = model.displayTrackChanged(to: "track-A") else { return XCTFail("应有令牌") }
        XCTAssertTrue(model.isLoading)

        model.receive("歌词 A", token: token, currentDisplayTrackId: "track-A")

        XCTAssertEqual(model.lyrics, "歌词 A")
        XCTAssertFalse(model.isLoading, "成功返回必须结束加载态")
    }

    func testNoLyricsResultStillClearsLoading() {
        var model = ScreenModel()
        guard let token = model.displayTrackChanged(to: "track-A") else { return XCTFail("应有令牌") }

        model.receive(nil, token: token, currentDisplayTrackId: "track-A")

        XCTAssertNil(model.lyrics, "无歌词应清空歌词")
        XCTAssertFalse(model.isLoading, "无歌词（nil 结果）也必须结束加载态，不得停在「正在加载歌词」")
    }

    /// 现场 bug 复现：结果恢复时当前展示曲目已变 → 守卫拒绝写回，但 loading 必须结束
    /// （旧实现 guard early return 不复位 lyricsLoading）。
    func testGuardEarlyReturnStillEndsLoading() {
        var model = ScreenModel()
        guard let token = model.displayTrackChanged(to: "track-A") else { return XCTFail("应有令牌") }
        XCTAssertTrue(model.isLoading)

        // 当前展示已换到 B（B 的新任务尚未 begin 的窗口）：A 的结果被拒，不得写回
        model.receive("歌词 A", token: token, currentDisplayTrackId: "track-B")

        XCTAssertNil(model.lyrics, "陈旧曲目的结果不得写回")
        XCTAssertFalse(model.isLoading, "守卫早退也必须结束本次请求的加载态")
    }

    /// 任务被取消 / 在写回前早退：defer 交还 loading，不得留在 true。
    func testCancelledTaskReleasesOwnLoading() {
        var model = ScreenModel()
        guard let token = model.displayTrackChanged(to: "track-A") else { return XCTFail("应有令牌") }
        XCTAssertTrue(model.isLoading)

        model.abandon(token)

        XCTAssertNil(model.lyrics)
        XCTAssertFalse(model.isLoading, "任务取消 / 早退后加载态必须结束")
    }

    /// 切歌：A 在途 → B 发起。A 迟到结果不写回、不清 B 的 loading；B 完成后才结束。
    func testStaleResultDoesNotStealNewTrackLoading() {
        var model = ScreenModel()
        guard let tokenA = model.displayTrackChanged(to: "track-A") else { return XCTFail("应有令牌") }
        guard let tokenB = model.displayTrackChanged(to: "track-B") else { return XCTFail("应有令牌") }
        XCTAssertEqual(model.state.loadingTrackId, "track-B")

        model.receive("歌词 A", token: tokenA, currentDisplayTrackId: "track-B")
        XCTAssertNil(model.lyrics, "旧曲目迟到结果不得覆盖新曲目")
        XCTAssertTrue(model.isLoading, "新曲目仍在加载，旧结果不得把 loading 清掉")
        XCTAssertEqual(model.state.loadingTrackId, "track-B")

        model.receive("歌词 B", token: tokenB, currentDisplayTrackId: "track-B")
        XCTAssertEqual(model.lyrics, "歌词 B")
        XCTAssertFalse(model.isLoading)
    }

    /// 当前曲目变为 nil：立刻结束 loading；在途旧请求迟到也不得把 loading 写回。
    func testTrackBecomingNilClearsLoadingImmediately() {
        var model = ScreenModel()
        guard let tokenA = model.displayTrackChanged(to: "track-A") else { return XCTFail("应有令牌") }
        XCTAssertTrue(model.isLoading)

        _ = model.displayTrackChanged(to: nil)
        XCTAssertFalse(model.isLoading, "displayTrack 变 nil 必须结束 loading")
        XCTAssertNil(model.state.loadingTrackId)

        model.receive("歌词 A", token: tokenA, currentDisplayTrackId: nil)
        XCTAssertNil(model.lyrics)
        XCTAssertFalse(model.isLoading, "迟到结果不得把无曲目状态的 loading 写回 true")
    }

    /// 同一首歌重发请求（如 onAppear + onChange 双触发）：旧令牌作废，只由最新请求结束 loading。
    func testSameTrackReissueSupersedesOldToken() {
        var state = LyricsLoadState()
        let first = state.begin(trackId: "track-A")
        let second = state.begin(trackId: "track-A")
        XCTAssertNotEqual(first, second, "同曲目重复发起也应得到不同代次")
        XCTAssertFalse(state.finish(first), "旧请求结束不得清掉新请求的 loading")
        XCTAssertTrue(state.isLoading)
        XCTAssertTrue(state.finish(second))
        XCTAssertFalse(state.isLoading)
    }

    /// 令牌带曲目标识：旧曲目令牌不能结束新曲目请求。
    func testOldTrackTokenCannotFinishNewTrackRequest() {
        var state = LyricsLoadState()
        let tokenA = state.begin(trackId: "track-A")
        let tokenB = state.begin(trackId: "track-B")
        XCTAssertFalse(state.finish(tokenA))
        XCTAssertTrue(state.isLoading)
        XCTAssertEqual(state.loadingTrackId, "track-B")
        XCTAssertTrue(state.finish(tokenB))
        XCTAssertFalse(state.isLoading)
    }

    /// 静默重取（已有歌词可显示）不显示加载卡；它仍接管所有权，旧 loading 请求被顶替。
    func testSilentReloadDoesNotShowLoadingAndSupersedesPendingLoading() {
        var state = LyricsLoadState()
        let silent = state.begin(trackId: "track-A", showsLoading: false)
        XCTAssertFalse(state.isLoading, "已有歌词时的静默重取不得把面板遮成加载卡")
        XCTAssertNil(state.loadingTrackId)
        XCTAssertTrue(state.isCurrent(silent))
        XCTAssertTrue(state.finish(silent))

        let pending = state.begin(trackId: "track-A")
        XCTAssertTrue(state.isLoading)
        let reload = state.begin(trackId: "track-A", showsLoading: false)
        XCTAssertFalse(state.isLoading, "静默重取接管后旧请求的 loading 归属作废")
        XCTAssertFalse(state.finish(pending))
        XCTAssertTrue(state.finish(reload))
    }

    func testCancelledWithoutRequestDoesNotResurrectState() {
        var state = LyricsLoadState()
        state.cancelAll()
        XCTAssertFalse(state.isLoading)
        let token = state.begin(trackId: "track-A")
        state.cancelAll()
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.finish(token), "cancelAll 之后旧令牌不得再改状态")
        XCTAssertFalse(state.isLoading)
    }

    // MARK: - 形状契约：唯一入口与三端接线

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TingFiMacTests
            .deletingLastPathComponent() // 仓库根
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testMacPlayerUsesSharedLoadState() throws {
        let view = try readSource("TingFi/Mac/MacPlayerView.swift")
        XCTAssertTrue(view.contains("@State var lyricsLoad = LyricsLoadState()"), "MacPlayerView 必须持有唯一状态机")
        XCTAssertFalse(view.contains("var lyricsLoading"), "不得再保留手写 Bool 加载态")

        let follow = try readSource("TingFi/Mac/MacPlayerView+TrackFollow.swift")
        XCTAssertTrue(follow.contains("lyricsLoad.begin(trackId:"), "歌词加载必须经状态机 begin")
        XCTAssertTrue(follow.contains("lyricsLoad.finish(token)"), "歌词加载必须经状态机 finish")
        XCTAssertTrue(follow.contains("lyricsLoad.cancelAll()"), "displayTrack 变 nil 分支必须结束 loading")
        XCTAssertFalse(follow.contains("lyricsLoading = true") || follow.contains("lyricsLoading = false"),
                       "禁止再手写加载态 Bool")
        XCTAssertTrue(follow.contains("defer { lyricsLoad.finish(token) }"),
                      "早退 / 取消出口必须有 defer 交还 loading")
    }

    func testIOSPlayerUsesSharedLoadState() throws {
        let view = try readSource("TingFi/Views/Player/PlayerView.swift")
        XCTAssertTrue(view.contains("@State var lyricsLoad = LyricsLoadState()"), "iOS 播放页必须持有唯一状态机")
        XCTAssertFalse(view.contains("isLoadingLyrics ="), "不得再手写加载态 Bool")

        let lyrics = try readSource("TingFi/Views/Player/PlayerView+TitleAndLyrics.swift")
        XCTAssertTrue(lyrics.contains("lyricsLoad.begin(trackId:"))
        XCTAssertTrue(lyrics.contains("lyricsLoad.finish(token)"))
        XCTAssertTrue(lyrics.contains("lyricsLoad.cancelAll()"), "无曲目早退分支必须结束 loading")
        XCTAssertFalse(lyrics.contains("isLoadingLyrics ="), "禁止再手写加载态 Bool")
        XCTAssertTrue(lyrics.contains("defer { lyricsLoad.finish(token) }"), "任务出口必须交还 loading")

        let gestures = try readSource("TingFi/Views/Player/PlayerView+PageGestures.swift")
        XCTAssertFalse(gestures.contains("isLoadingLyrics"), "消费点改读状态机")
    }

    func testCarPlayPageUsesSharedLoadState() throws {
        let page = try readSource("TingFi/CarPlay+PlayerPage.swift")
        XCTAssertTrue(page.contains("private var lyricsLoad = LyricsLoadState()"), "CarPlay 播放页必须持有唯一状态机")
        XCTAssertFalse(page.contains("isLoadingLyrics"), "不得再手写加载态 Bool")
        XCTAssertTrue(page.contains("lyricsLoad.begin(trackId:"))
        XCTAssertTrue(page.contains("lyricsLoad.finish(token)"))
        XCTAssertTrue(page.contains("lyricsLoad.cancelAll()"), "切歌 / 无曲目必须结束旧 loading")
    }
}
