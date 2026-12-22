//
//  WebDAVWriteBackPlanTests.swift
//  TingFiTests
//
//  网络曲库 · 刮削写回纯逻辑防回归（2026-12-22）：临时路径 / 目标路径 / MOVE 结果判定。
//

import Foundation
import Testing

@testable import TingFi

struct WebDAVWriteBackPlanTests {
    @Test("临时路径：同目录 + 隐藏文件 + 唯一后缀 + 保留扩展名")
    func temporaryPathSameDirectoryUniqueSuffix() {
        let path = WebDAVWriteBackPlan.temporaryPath(for: "music/album/a.mp3", token: "abc123")
        #expect(path == "music/album/.a.tingfi-tmp-abc123.mp3")
        #expect(path.deletingPrefix == "music/album/")
    }

    @Test("临时路径：不同 token 产生不同路径（防并发冲突）")
    func temporaryPathTokenChangesName() {
        let first = WebDAVWriteBackPlan.temporaryPath(for: "a.mp3", token: "one")
        let second = WebDAVWriteBackPlan.temporaryPath(for: "a.mp3", token: "two")
        #expect(first != second)
        #expect(first == ".a.tingfi-tmp-one.mp3")
        #expect(second == ".a.tingfi-tmp-two.mp3")
    }

    @Test("临时路径：无扩展名也保持同目录")
    func temporaryPathWithoutExtension() {
        #expect(WebDAVWriteBackPlan.temporaryPath(for: "music/song", token: "t") == "music/.song.tingfi-tmp-t")
    }

    @Test("目标路径：不改名 = 原 remotePath")
    func targetPathWithoutRename() {
        #expect(WebDAVWriteBackPlan.targetPath(originalRemotePath: "music/a.mp3", renamedFileName: nil) == "music/a.mp3")
        #expect(WebDAVWriteBackPlan.targetPath(originalRemotePath: "music/a.mp3", renamedFileName: "  ") == "music/a.mp3")
    }

    @Test("目标路径：改名 = 同目录 + 新文件名（只取末段，不跳出同目录）")
    func targetPathWithRenameStaysInSameDirectory() {
        #expect(
            WebDAVWriteBackPlan.targetPath(originalRemotePath: "music/a.mp3", renamedFileName: "Artist - Title.mp3")
                == "music/Artist - Title.mp3"
        )
        #expect(
            WebDAVWriteBackPlan.targetPath(originalRemotePath: "music/a.mp3", renamedFileName: "../evil/x.mp3")
                == "music/x.mp3"
        )
        #expect(
            WebDAVWriteBackPlan.targetPath(originalRemotePath: "a.mp3", renamedFileName: "Title.mp3")
                == "Title.mp3"
        )
    }

    @Test("降级直接 PUT 判据：仅不改名（target == original）允许")
    func directPutFallbackOnlyWhenNotRenamed() {
        #expect(WebDAVWriteBackPlan.allowsDirectPutFallback(
            originalRemotePath: "music/a.mp3",
            targetPath: "music/a.mp3"
        ))
        #expect(!WebDAVWriteBackPlan.allowsDirectPutFallback(
            originalRemotePath: "music/a.mp3",
            targetPath: "music/Artist - Title.mp3"
        ))
    }

    @Test("MOVE 成功（nil 错误）→ done")
    func moveOutcomeSuccess() {
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: nil) == .done)
    }

    @Test("MOVE 不支持（405/501 映射 .notSupported）→ fallbackDirectPut")
    func moveOutcomeNotSupportedFallsBack() {
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.notSupported) == .fallbackDirectPut)
    }

    @Test("MOVE 冲突（412）→ fail(target_exists)，不静默覆盖")
    func moveOutcomeConflictFails() {
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.conflict) == .fail(reason: "target_exists"))
    }

    @Test("MOVE 其他错误 → 分类 fail(reason)")
    func moveOutcomeOtherErrorsAreClassified() {
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.unauthorized) == .fail(reason: "unauthorized"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.forbidden) == .fail(reason: "forbidden"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.notFound) == .fail(reason: "not_found"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.insufficientStorage) == .fail(reason: "insufficient_storage"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.serverError(503)) == .fail(reason: "server_error_503"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.timeout) == .fail(reason: "timeout"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.network) == .fail(reason: "network"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.cancelled) == .fail(reason: "cancelled"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVWriteError.renameNotSupported) == .fail(reason: "rename_not_supported"))
    }

    @Test("MOVE 取消 → fail(cancelled)；非写通道错误 → fail(move_failed)")
    func moveOutcomeCancellationAndUnknown() {
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: CancellationError()) == .fail(reason: "cancelled"))
        #expect(WebDAVWriteBackPlan.moveOutcome(forMoveError: WebDAVError.network) == .fail(reason: "move_failed"))
    }
}

private extension String {
    var deletingPrefix: String? {
        guard let range = range(of: "/", options: .backwards) else { return nil }
        return String(self[..<range.upperBound])
    }
}
