//
//  DSQSharedMigratorTests.swift
//  TingFiTests
//
//  共享资源迁移器 `DSQSharedMigrator.run(items:markerURL:options:)` 的磁盘级测试：
//  在 /tmp 下造真实源/目标目录，断言 Report 的 outcome 分布 **以及** 文件系统终态
//  （文件在/不在、是不是 symlink、marker 有没有落盘），不只断言文本。
//  覆盖：dry-run、同卷 move、跨卷 copy、marker 幂等、目标三态（absent/空/非空）、
//  部分失败回滚（move 与 copy 两路，含「回滚把副本搬回源」以及源被占用/搬回失败时保留副本）、
//  marker 写失败回滚、源已是 symlink、
//  源=目标、源缺失、不留 symlink、symlink 失败只警告、
//  跨卷删源失败时保留副本（源与副本绝不双删）、moved 回滚搬回失败/目标丢失告警、
//  marker 写失败叠加回滚失败的可操作提示、measure 统计。
//

import Foundation
import Testing

@testable import TingFi

struct DSQSharedMigratorTests {
    // MARK: - 沙盒与辅助

    /// 每个用例一个 /tmp 沙盒；清理前统一恢复权限（用例里会 chmod 只读）。
    private struct Sandbox {
        let url: URL

        init() throws {
            url = URL(fileURLWithPath: "/tmp/tingfi-dsq-migrator-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func path(_ components: String...) -> URL {
            components.reduce(url) { $0.appendingPathComponent($1) }
        }

        func clean() {
            let fm = FileManager.default
            if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
                for case let child as URL in enumerator {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: child.path)
                }
            }
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            try? fm.removeItem(at: url)
        }
    }

    private enum Fx {
        static var fm: FileManager { .default }

        /// 逐段拼接路径（URL.appendingPathComponent 只接受单个组件）。
        static func path(_ base: URL, _ components: String...) -> URL {
            components.reduce(base) { $0.appendingPathComponent($1) }
        }

        @discardableResult
        static func writeFile(_ url: URL, bytes: Int) throws -> URL {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: bytes).write(to: url)
            return url
        }

        static func exists(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.path)
        }

        static func isDirectory(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }

        static func isSymlink(_ url: URL) -> Bool {
            guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return false }
            return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
        }

        static func linkDestination(_ url: URL) -> String? {
            try? fm.destinationOfSymbolicLink(atPath: url.path)
        }

        static func contents(_ url: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        }

        static func item(
            _ name: String,
            _ source: URL,
            _ destination: URL,
            leavesSymlink: Bool = true
        ) -> DSQSharedMigrator.Item {
            DSQSharedMigrator.Item(name: name, source: source, destination: destination, leavesSymlink: leavesSymlink)
        }

        static func outcomes(_ report: DSQSharedMigrator.Report) -> [DSQSharedMigrator.Outcome] {
            report.items.map(\.outcome)
        }

        static func marker(in sandbox: Sandbox) -> URL {
            sandbox.path(DSQSharedMigrator.markerFileName)
        }
    }

    /// 只在「回滚搬回失败」用例里用：目标路径命中前缀时让 moveItem 抛错
    /// （模拟权限不足 / 目标目录消失）。生产代码不需要为此加 seam。
    private final class BlockedMoveFileManager: FileManager {
        var blockedDestinationPrefix = ""

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            if !blockedDestinationPrefix.isEmpty, dstURL.path.hasPrefix(blockedDestinationPrefix) {
                throw CocoaError(.fileWriteNoPermission)
            }
            try super.moveItem(at: srcURL, to: dstURL)
        }
    }

    /// 只在「跨卷删源失败」用例里用：对指定前缀调用 removeItem 时抛错
    /// （模拟目录被占用 / 递归删除中途失败）。生产代码不需要为此加 seam。
    private final class FailingRemoveFileManager: FileManager {
        var blockedRemovePrefix = ""

        override func removeItem(at url: URL) throws {
            if !blockedRemovePrefix.isEmpty, url.path.hasPrefix(blockedRemovePrefix) {
                throw CocoaError(.fileWriteNoPermission)
            }
            try super.removeItem(at: url)
        }
    }

    /// 只在「moved 回滚时目标副本已消失」用例里用：blockMoveTo 命中时先删掉指定副本再抛错，
    /// 模拟迁移中途目标被外部抹掉。生产代码不需要为此加 seam。
    private final class VanishingMoveFileManager: FileManager {
        var blockMoveTo = ""
        var deleteBeforeBlocking: URL?

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            if !blockMoveTo.isEmpty, dstURL.path == blockMoveTo {
                if let victim = deleteBeforeBlocking {
                    try? super.removeItem(at: victim)
                }
                throw CocoaError(.fileWriteNoPermission)
            }
            try super.moveItem(at: srcURL, to: dstURL)
        }
    }

    // MARK: - dry-run

    @Test func dryRunPlansWithoutTouchingDisk() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 3)
        try Fx.writeFile(Fx.path(source, "nested", "b.bin"), bytes: 5)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker
        )

        #expect(report.dryRun)
        #expect(Fx.outcomes(report) == [.planned])
        #expect(report.hasWork)
        #expect(report.succeeded)
        #expect(Fx.isDirectory(source))
        #expect(!Fx.isSymlink(source))
        #expect(!Fx.exists(destination))
        #expect(!Fx.exists(marker))
    }

    // MARK: - 同卷 / 跨卷执行

    @Test func sameVolumeMovesFilesAndLeavesSymlink() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 3)
        try Fx.writeFile(Fx.path(source, "nested", "b.bin"), bytes: 5)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.moved])
        #expect(report.succeeded)
        #expect(Fx.isSymlink(source))
        let linkTarget = Fx.linkDestination(source)
        #expect(linkTarget.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            == destination.standardizedFileURL.path)
        #expect(Fx.contents(destination) == ["a.bin", "nested"])
        #expect(Fx.exists(Fx.path(destination, "nested", "b.bin")))
        #expect(Fx.exists(marker))
        let measured = try DSQSharedMigrator.measure(destination)
        #expect(measured == DSQSharedMigrator.Measurement(files: 2, bytes: 8))
    }

    @Test func crossVolumeCopiesThenDeletesSource() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "RecommendationModels")
        try Fx.writeFile(source.appendingPathComponent("model.json"), bytes: 7)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in false })
        )

        #expect(Fx.outcomes(report) == [.copied])
        #expect(Fx.isSymlink(source))
        #expect(Fx.contents(destination) == ["model.json"])
        let measured = try DSQSharedMigrator.measure(destination)
        #expect(measured == DSQSharedMigrator.Measurement(files: 1, bytes: 7))
    }

    @Test func secondRunIsIdempotentViaMarker() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 4)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)
        let item = Fx.item("models", source, destination)

        _ = DSQSharedMigrator().run(
            items: [item],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )
        let markerBefore = try String(contentsOf: marker, encoding: .utf8)

        let second = DSQSharedMigrator().run(
            items: [item],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false)
        )

        #expect(Fx.outcomes(second) == [.alreadyMigrated])
        #expect(!second.hasWork)
        #expect(second.succeeded)
        #expect(Fx.isSymlink(source))
        let markerAfter = try String(contentsOf: marker, encoding: .utf8)
        #expect(markerAfter == markerBefore)
    }

    @Test func existingMarkerSkipsWorkEvenInDryRun() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 4)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)
        try Data("v1\n".utf8).write(to: marker)

        let report = DSQSharedMigrator().run(items: [Fx.item("models", source, destination)], markerURL: marker)

        #expect(report.dryRun)
        #expect(Fx.outcomes(report) == [.alreadyMigrated])
        #expect(Fx.isDirectory(source))
        #expect(!Fx.isSymlink(source))
        #expect(!Fx.exists(destination))
        let markerContents = try String(contentsOf: marker, encoding: .utf8)
        #expect(markerContents == "v1\n")
    }

    // MARK: - destinationState 四种状态

    @Test func emptyDestinationDirectoryIsReplaced() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 2)
        let destination = sandbox.path("dst", "Models")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.moved])
        #expect(Fx.contents(destination) == ["a.bin"])
    }

    @Test func nonEmptyDestinationBlocksWholeBatch() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")
        try Fx.writeFile(destination1.appendingPathComponent("existing.bin"), bytes: 9)

        let source2 = sandbox.path("src2", "B")
        try Fx.writeFile(source2.appendingPathComponent("b.bin"), bytes: 2)
        let destination2 = sandbox.path("dst2", "B")

        let marker = Fx.marker(in: sandbox)
        let report = DSQSharedMigrator().run(
            items: [Fx.item("a", source1, destination1), Fx.item("b", source2, destination2)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.destinationNotEmpty, .skipped])
        #expect(!report.succeeded)
        #expect(Fx.contents(source1) == ["a.bin"])
        #expect(Fx.contents(destination1) == ["existing.bin"])
        #expect(Fx.isDirectory(source2))
        #expect(!Fx.exists(destination2))
        #expect(!Fx.exists(marker))
    }

    @Test func regularFileAtDestinationAlsoBlocks() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 2)
        let destination = sandbox.path("dst", "Models")
        try Fx.writeFile(destination, bytes: 1)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.destinationNotEmpty])
        #expect(Fx.isDirectory(source))
        let destinationBytes = try Data(contentsOf: destination)
        #expect(destinationBytes.count == 1)
    }

    // MARK: - 部分失败回滚

    @Test func partialFailureRollsBackMovedItems() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")

        // 目标父路径上放一个普通文件 → perform 的 createDirectory 必然抛错。
        let blocker = sandbox.path("blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let source2 = sandbox.path("src2", "B")
        try Fx.writeFile(source2.appendingPathComponent("b.bin"), bytes: 2)
        let destination2 = sandbox.path("blocker", "sub", "B")

        let source3 = sandbox.path("src3", "C")
        try Fx.writeFile(source3.appendingPathComponent("c.bin"), bytes: 2)
        let destination3 = sandbox.path("dst3", "C")

        let marker = Fx.marker(in: sandbox)
        let report = DSQSharedMigrator().run(
            items: [
                Fx.item("a", source1, destination1),
                Fx.item("b", source2, destination2),
                Fx.item("c", source3, destination3),
            ],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.moved, .failed, .skipped])
        // 已 move 的 a 被回滚：源目录恢复、目标不残留。
        #expect(Fx.isDirectory(source1))
        #expect(!Fx.isSymlink(source1))
        #expect(Fx.contents(source1) == ["a.bin"])
        #expect(!Fx.exists(destination1))
        // 失败项 b 的源原样保留；c 未执行。
        #expect(Fx.isDirectory(source2))
        #expect(Fx.contents(source2) == ["b.bin"])
        #expect(!Fx.exists(destination3))
        #expect(!Fx.exists(marker))
    }

    @Test func partialFailureAfterCrossVolumeCopyRestoresMigratedSource() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")

        let blocker = sandbox.path("blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let source2 = sandbox.path("src2", "B")
        try Fx.writeFile(source2.appendingPathComponent("b.bin"), bytes: 2)
        let destination2 = sandbox.path("blocker", "sub", "B")

        let marker = Fx.marker(in: sandbox)
        let report = DSQSharedMigrator().run(
            items: [Fx.item("a", source1, destination1), Fx.item("b", source2, destination2)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in false })
        )

        #expect(Fx.outcomes(report) == [.copied, .failed])
        // 跨卷 copy 已在 perform 里删源，回滚必须把副本**搬回源位置**
        // （旧实现只删副本 → 源与副本同时消失 = 用户丢歌）。
        #expect(Fx.isDirectory(source1))
        #expect(!Fx.isSymlink(source1))
        #expect(Fx.contents(source1) == ["a.bin"])
        let restored = try Data(contentsOf: source1.appendingPathComponent("a.bin"))
        #expect(restored.count == 2)
        let measured = try DSQSharedMigrator.measure(source1)
        #expect(measured == DSQSharedMigrator.Measurement(files: 1, bytes: 2))
        // 目标侧无残留
        #expect(!Fx.exists(destination1))
        // 失败项源原样保留
        #expect(Fx.isDirectory(source2))
        #expect(Fx.contents(source2) == ["b.bin"])
        #expect(!Fx.exists(marker))
        // 「已回滚 N 项」必须真的插值出数字，而不是字面量 (applied.count)。
        #expect(report.warnings.count == 1)
        #expect(report.warnings.contains { $0.contains("已回滚 1 项") })
    }

    @Test func rollbackKeepsCopyWhenSourcePathIsOccupied() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        // A：跨卷 copy 成功后删源。
        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")

        // B：目标落在 A 的源路径下 —— A 删源后 B 的 createDirectory 会把 A 的源路径重建出来，
        // 使回滚 A 时「源已被占用」。
        let sourceB = sandbox.path("srcB", "B.bin")
        try Fx.writeFile(sourceB, bytes: 2)
        let destinationB = Fx.path(source1, "sub", "B")

        // C：目标父路径被普通文件占住 → perform 必然抛错，触发整批回滚。
        let blocker = sandbox.path("blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let sourceC = sandbox.path("srcC", "C.bin")
        try Fx.writeFile(sourceC, bytes: 2)
        let destinationC = sandbox.path("blocker", "sub", "C")

        let report = DSQSharedMigrator().run(
            items: [
                Fx.item("a", source1, destination1),
                Fx.item("b", sourceB, destinationB),
                Fx.item("c", sourceC, destinationC),
            ],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in false })
        )

        #expect(Fx.outcomes(report) == [.copied, .copied, .failed])
        // 不覆盖：源路径仍是 B 建出来的目录（只有 sub），没有写回 a.bin。
        #expect(Fx.isDirectory(source1))
        #expect(Fx.contents(source1) == ["sub"])
        // 不删除：副本保留在目标侧，数据没丢；B 自己的副本照常搬回。
        #expect(Fx.contents(destination1) == ["a.bin"])
        #expect(Fx.exists(sourceB))
        #expect(report.warnings.contains { $0.contains("已被占用") })
        #expect(report.warnings.contains { $0.contains("已回滚 2 项") })
    }

    @Test func rollbackKeepsCopyWhenRestoreIsBlocked() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")

        let blocker = sandbox.path("blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let source2 = sandbox.path("src2", "B")
        try Fx.writeFile(source2.appendingPathComponent("b.bin"), bytes: 2)
        let destination2 = sandbox.path("blocker", "sub", "B")

        // 回滚搬回源时抛错（模拟权限不足 / 目标目录消失）。iOS 目标没有 Process/ACL，
        // 而 POSIX 0500 会连 perform 里「删源」一起禁掉，故按目标路径注入 moveItem 失败。
        let fm = BlockedMoveFileManager()
        fm.blockedDestinationPrefix = sandbox.path("src1").path

        let report = DSQSharedMigrator(fileManager: fm).run(
            items: [Fx.item("a", source1, destination1), Fx.item("b", source2, destination2)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in false })
        )

        #expect(Fx.outcomes(report) == [.copied, .failed])
        // 源不丢：搬回失败后副本必须留在目标侧（绝不为了「干净」删掉）。
        #expect(!Fx.exists(source1))
        #expect(Fx.contents(destination1) == ["a.bin"])
        let measured = try DSQSharedMigrator.measure(destination1)
        #expect(measured == DSQSharedMigrator.Measurement(files: 1, bytes: 2))
        #expect(report.warnings.contains { $0.contains("搬回失败") })
    }

    @Test func markerWriteFailureRollsBackAndReportsFailure() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 3)
        let destination = sandbox.path("dst", "Models")

        // marker 父路径被普通文件占住 → writeMarker 的 createDirectory 失败。
        let blocker = sandbox.path("marker-blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let marker = sandbox.path("marker-blocker", "nested", DSQSharedMigrator.markerFileName)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.failed])
        #expect(report.warnings.count == 1)
        #expect(report.warnings.first?.contains("marker 写入失败") == true)
        #expect(Fx.isDirectory(source))
        #expect(!Fx.isSymlink(source))
        #expect(Fx.contents(source) == ["a.bin"])
        #expect(!Fx.exists(destination))
        #expect(!Fx.exists(marker))
    }

    // MARK: - 预检分支

    @Test func sourceSymlinkCountsAsAlreadyMigrated() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let real = sandbox.path("real", "Models")
        try Fx.writeFile(real.appendingPathComponent("a.bin"), bytes: 2)
        let source = sandbox.path("src", "Models")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: real)
        let destination = sandbox.path("dst", "Models")

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false)
        )

        #expect(Fx.outcomes(report) == [.alreadyAtDestination])
        #expect(!Fx.exists(destination))
        #expect(Fx.contents(real) == ["a.bin"])
        // 非 dry-run 且未被阻塞时 marker 照常落盘（即使没有实际搬迁）。
        #expect(Fx.exists(Fx.marker(in: sandbox)))
    }

    @Test func identicalSourceAndDestinationCountsAsAlreadyAtDestination() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let shared = sandbox.path("shared", "Models")
        try Fx.writeFile(shared.appendingPathComponent("a.bin"), bytes: 2)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", shared, shared)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false)
        )

        #expect(Fx.outcomes(report) == [.alreadyAtDestination])
        #expect(Fx.isDirectory(shared))
        #expect(!Fx.isSymlink(shared))
    }

    @Test func missingSourceDoesNotBlockOtherItems() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let missing = sandbox.path("gone", "Models")
        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 2)
        let destination = sandbox.path("dst", "Models")

        let report = DSQSharedMigrator().run(
            items: [Fx.item("gone", missing, sandbox.path("dst", "Gone")), Fx.item("models", source, destination)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.missingSource, .moved])
        #expect(report.succeeded)
        #expect(report.hasWork)
        #expect(Fx.contents(destination) == ["a.bin"])
    }

    // MARK: - symlink 行为

    @Test func leaveSymlinksDisabledCreatesNoLink() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 2)
        let destination = sandbox.path("dst", "Models")

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination, leavesSymlink: false)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.moved])
        #expect(!Fx.exists(source))
        #expect(!Fx.isSymlink(source))
        #expect(Fx.contents(destination) == ["a.bin"])
    }

    // MARK: - 跨卷删源失败

    @Test func crossVolumeSourceRemovalFailureKeepsCopy() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        // 真机路径：源父目录只读，copy 成功、unlink 源失败。
        let readOnlyParent = sandbox.path("ro-src-parent")
        try FileManager.default.createDirectory(at: readOnlyParent, withIntermediateDirectories: true)
        // 源必须是目录（真实迁移单位是 Models 目录），否则 copyItem 会把 dst/Models 变成文件。
        let source = readOnlyParent.appendingPathComponent("Models")
        try Fx.writeFile(source.appendingPathComponent("model.json"), bytes: 2)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyParent.path)

        let report = DSQSharedMigrator().run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in false })
        )

        #expect(Fx.outcomes(report) == [.failed])
        #expect(!report.succeeded)
        // removeItem 对目录是递归删除：可写的子项已被删掉，最后删目录本身才失败。
        // 所以源只剩空壳（Models 目录在、内容没了）——这正是本用例存在的理由：
        // 数据安全必须由「副本完整保留」保证，而不是靠源原样还在。
        #expect(Fx.exists(source))
        #expect(Fx.contents(source) == [])
        #expect(Fx.contents(destination) == ["model.json"])
        #expect(try DSQSharedMigrator.measure(destination)
            == DSQSharedMigrator.Measurement(files: 1, bytes: 2))
        #expect(report.warnings.count == 2)
        #expect(report.warnings.contains { $0.contains("已回滚 0 项") })
        #expect(report.warnings.contains { $0.contains("已保留迁移副本 \(destination.path)") })
        #expect(!Fx.exists(marker))
    }

    @Test func crossVolumeSourceRemovalFailureKeepsCopyWhenRemoveThrows() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        // 目录递归删除中途失败：注入 removeItem 抛错，不依赖文件权限。
        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 3)
        try Fx.writeFile(Fx.path(source, "nested", "b.bin"), bytes: 5)
        let destination = sandbox.path("dst", "Models")
        let marker = Fx.marker(in: sandbox)

        let fm = FailingRemoveFileManager()
        fm.blockedRemovePrefix = source.path

        let report = DSQSharedMigrator(fileManager: fm).run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in false })
        )

        #expect(Fx.outcomes(report) == [.failed])
        #expect(!report.succeeded)
        // 源与副本都在，且副本内容完整 —— 这是本次最重要的数据安全断言。
        #expect(Fx.contents(source) == ["a.bin", "nested"])
        #expect(Fx.contents(destination) == ["a.bin", "nested"])
        #expect(try DSQSharedMigrator.measure(source)
            == DSQSharedMigrator.Measurement(files: 2, bytes: 8))
        #expect(try DSQSharedMigrator.measure(destination)
            == DSQSharedMigrator.Measurement(files: 2, bytes: 8))
        // report 点名副本路径，并按 failed 处理（不算迁移成功）。
        #expect(report.items.first?.message == "源未清除，迁移副本已保留在 \(destination.path)")
        #expect(report.warnings.count == 2)
        #expect(report.warnings.contains { $0.contains("已保留迁移副本 \(destination.path)") })
        #expect(!Fx.exists(marker))
    }

    @Test func rollbackMoveBackFailureWarnsWithDestination() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")

        let blocker = sandbox.path("blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let source2 = sandbox.path("src2", "B")
        try Fx.writeFile(source2.appendingPathComponent("b.bin"), bytes: 2)
        let destination2 = sandbox.path("blocker", "sub", "B")

        // 搬回目标是 a 的源路径 → 只有回滚会被拦，perform 的 move 不受影响。
        let fm = BlockedMoveFileManager()
        fm.blockedDestinationPrefix = source1.path

        let report = DSQSharedMigrator(fileManager: fm).run(
            items: [Fx.item("a", source1, destination1), Fx.item("b", source2, destination2)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.moved, .failed])
        // 搬回失败时数据留在目标侧，warning 必须点名 destination，不能假装已回滚。
        #expect(!Fx.exists(source1))
        #expect(Fx.contents(destination1) == ["a.bin"])
        #expect(report.warnings.count == 2)
        #expect(report.warnings.contains { $0.contains("已回滚 1 项") })
        #expect(report.warnings.contains {
            $0.contains("源未还原") && $0.contains("数据在 \(destination1.path)")
        })
        #expect(!Fx.exists(Fx.marker(in: sandbox)))
    }

    @Test func rollbackOfMovedItemWarnsWhenBothSidesAreGone() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source1 = sandbox.path("src1", "A")
        try Fx.writeFile(source1.appendingPathComponent("a.bin"), bytes: 2)
        let destination1 = sandbox.path("dst1", "A")

        let source2 = sandbox.path("src2", "B")
        try Fx.writeFile(source2.appendingPathComponent("b.bin"), bytes: 2)
        let destination2 = sandbox.path("dst2", "B")

        // b 的迁移失败时，a 的目标副本已被外部抹掉 → 回滚发现两侧都不在（真丢）。
        let fm = VanishingMoveFileManager()
        fm.blockMoveTo = destination2.path
        fm.deleteBeforeBlocking = destination1

        let report = DSQSharedMigrator(fileManager: fm).run(
            items: [Fx.item("a", source1, destination1), Fx.item("b", source2, destination2)],
            markerURL: Fx.marker(in: sandbox),
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.moved, .failed])
        #expect(report.warnings.count == 2)
        #expect(report.warnings.contains {
            $0.contains("源与目标都不存在") && $0.contains(source1.path) && $0.contains(destination1.path)
        })
    }

    @Test func markerWriteFailureWithFailedRollbackAddsActionableHint() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let source = sandbox.path("src", "Models")
        try Fx.writeFile(source.appendingPathComponent("a.bin"), bytes: 3)
        let destination = sandbox.path("dst", "Models")

        let blocker = sandbox.path("marker-blocker")
        try Fx.writeFile(blocker, bytes: 1)
        let marker = sandbox.path("marker-blocker", "nested", DSQSharedMigrator.markerFileName)

        // marker 写失败 + 搬回源也失败：数据留在目标侧，必须给出可操作提示。
        let fm = BlockedMoveFileManager()
        fm.blockedDestinationPrefix = source.path

        let report = DSQSharedMigrator(fileManager: fm).run(
            items: [Fx.item("models", source, destination)],
            markerURL: marker,
            options: DSQSharedMigrator.Options(dryRun: false, sameVolume: { _, _ in true })
        )

        #expect(Fx.outcomes(report) == [.failed])
        #expect(!Fx.exists(source))
        #expect(Fx.contents(destination) == ["a.bin"])
        #expect(try DSQSharedMigrator.measure(destination)
            == DSQSharedMigrator.Measurement(files: 1, bytes: 3))
        #expect(report.warnings.count == 3)
        #expect(report.warnings.contains { $0.contains("marker 写入失败") })
        #expect(report.warnings.contains { $0.contains("源未还原") })
        #expect(report.warnings.contains {
            $0.contains("回滚未完成") && $0.contains(destination.path)
        })
        #expect(!Fx.exists(marker))
    }

    // MARK: - measure 统计

    @Test func measureCountsRegularFilesRecursively() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let directory = sandbox.path("measure")
        try Fx.writeFile(directory.appendingPathComponent("a.bin"), bytes: 3)
        try Fx.writeFile(Fx.path(directory, "sub", "b.bin"), bytes: 5)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("empty"), withIntermediateDirectories: true)

        let measured = try DSQSharedMigrator.measure(directory)
        #expect(measured == DSQSharedMigrator.Measurement(files: 2, bytes: 8))

        let single = try DSQSharedMigrator.measure(directory.appendingPathComponent("a.bin"))
        #expect(single == DSQSharedMigrator.Measurement(files: 1, bytes: 3))

        let absent = try DSQSharedMigrator.measure(sandbox.path("never-created"))
        #expect(absent == DSQSharedMigrator.Measurement(files: 0, bytes: 0))
    }

    @Test func measureDoesNotFollowSymlinkedDirectories() throws {
        let sandbox = try Sandbox()
        defer { sandbox.clean() }

        let measured = sandbox.path("measured")
        try Fx.writeFile(measured.appendingPathComponent("real.bin"), bytes: 4)
        let outside = sandbox.path("outside")
        try Fx.writeFile(outside.appendingPathComponent("big.bin"), bytes: 100)
        try FileManager.default.createSymbolicLink(
            at: measured.appendingPathComponent("link"),
            withDestinationURL: outside
        )

        let result = try DSQSharedMigrator.measure(measured)
        #expect(result == DSQSharedMigrator.Measurement(files: 1, bytes: 4))
    }
}
