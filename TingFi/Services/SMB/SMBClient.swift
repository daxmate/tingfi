//
//  SMBClient.swift
//  TingFi
//
//  网络曲库 SMB 批次 M0 · AMSMB2 最小异步封装（2026-12-22）。
//
//  范围（用户 2026-12-22 拍板）：本批只做依赖接入 + 最小客户端封装 + 编译级验证；
//  不做设置页 / 浏览页 / 播放 / 入库 / 写回（下一批）。接口为下一批铺好：
//  - verify（登录校验）/ listShares / connect / listDirectory / read / download（含取消）。
//  - 显式凭据参数由 SMBConnectionConfiguration + password 传入；本层不持久化任何东西。
//
//  非显然约束（读 AMSMB2 4.0.3 源码核实）：
//  - **SMB3 加密**：connectShare(name:encrypted:) → libsmb2 seal；服务器不支持时连接直接失败。
//  - **强制签名**：AMSMB2 4.0.3 公开 API 没有入口 —— 内部固定 securityMode = [.enabled]
//    （服务器要求签名时 libsmb2 会自动签名），但无法强制 required，也不暴露 SMB 版本下限。
//    需要强制签名只能改库（fork/补丁把 securityMode 设为 .required）或服务端策略兜底。
//  - **domain 为空**时原样传给 SMB2Manager(url:domain:credential:)：AMSMB2 会再从用户名里解析
//    `domain;user` / `workstation\user`；拆分表单的裸用户名不受影响。
//  - **guest**：isGuest = true 时以用户名 "guest"、空密码登录（libsmb2 guest 约定），忽略
//    configuration.username / password。
//  - **取消**：统一抛 SMBError.cancelled。libsmb2 调用本身是同步阻塞的（AMSMB2 无法中途打断），
//    所以取消靠 AMSMB2 的 progress 回调返回 false 中止读取；download 按 4 MiB 分块读，
//    最长延迟一块（read 单次调用可能读完整个请求范围才返回）。
//  - 错误一律 SMBError.map（唯一映射入口）；条目属性字典来自 [URLResourceKey: any Sendable]，
//    数值是 NSNumber（不是 Int64/Bool），读取时统一过 int64Value/boolValue。
//

import AMSMB2
import Foundation
import os

actor SMBClient {
    /// 下载分块大小（同时是取消响应粒度）。
    private static let downloadChunkSize: Int64 = 4 * 1024 * 1024

    /// 分块读所需的不变上下文（参数超过 5 个时归组成 Sendable 值）。
    private struct DownloadContext: Sendable {
        let manager: SMB2Manager
        let path: String
        let total: Int64
        let progress: (@Sendable (Int64, Int64) -> Bool)?
    }

    private let configuration: SMBConnectionConfiguration
    private let password: String
    private var manager: SMB2Manager?
    private var connectedShare: String?

    /// - Parameters:
    ///   - configuration: 连接配置（host/port/share/username/domain/guest/encryption/timeout）
    ///   - password: 明文密码（下一批从 Keychain 取；本层不落盘）
    init(configuration: SMBConnectionConfiguration, password: String) {
        self.configuration = configuration
        self.password = password
    }

    // MARK: - 连接

    /// 登录校验：配置了共享 → 连接该共享；未配置共享 → 列共享（两者都要过一次认证）。
    func verify() async throws {
        if let share = configuration.share, !share.isEmpty {
            try await connectShare(share)
        } else {
            _ = try await listShares()
        }
    }

    /// 连接配置里的共享（已连接则直接返回）。共享未配置 → SMBError.missingShare。
    func connect() async throws {
        guard let share = configuration.share, !share.isEmpty else { throw SMBError.missingShare }
        try await connectShare(share)
    }

    /// 断开当前共享连接（不抛错；下次操作自动重连）。
    func disconnect() async {
        guard let manager else { return }
        try? await manager.disconnectShare(gracefully: false)
        self.manager = nil
        connectedShare = nil
    }

    // MARK: - 共享

    /// 列出服务器上的磁盘共享（AMSMB2 内部连 IPC$ 枚举，不要求先 connect）。
    ///
    /// - Parameter includeHidden: false（默认）隐藏管理共享（$ 结尾 / IPC$）；true 全部列出。
    /// - Returns: 按名称本地化排序的共享列表；comment 为空 → nil。
    func listShares(includeHidden: Bool = false) async throws -> [SMBShare] {
        let manager = try makeManager()
        let listed: [(name: String, comment: String)]
        do {
            listed = try await manager.listShares(enumerateHidden: includeHidden)
        } catch {
            throw SMBError.map(error)
        }
        return listed
            .map { SMBShare(name: $0.name, comment: $0.comment.isEmpty ? nil : $0.comment) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - 目录

    /// 列出目录的直接子项（目录优先 + 名称本地化排序）。
    /// - Parameter path: 相对共享根的明文路径（"" = 共享根）。
    func listDirectory(path: String = "") async throws -> [SMBEntry] {
        let manager = try await connectedManager()
        let remotePath = try Self.remotePath(path)
        let entries: [SMBEntry] = try await withCheckedThrowingContinuation { continuation in
            manager.contentsOfDirectory(atPath: remotePath) { result in
                switch result {
                case .success(let attributes):
                    continuation.resume(returning: attributes.compactMap(Self.entry(from:)))
                case .failure(let error):
                    continuation.resume(throwing: SMBError.map(error))
                }
            }
        }
        return SMBEntry.displaySorted(entries)
    }

    // MARK: - 读

    /// 从 offset 读 length 字节（越界时返回实际可用字节；文件不存在抛 .notFound）。
    /// 取消：Task 取消 → 尽快中止并抛 SMBError.cancelled。
    func read(at path: String, offset: Int64 = 0, length: Int) async throws -> Data {
        guard offset >= 0, length >= 0 else { throw SMBError.invalidArgument }
        let (end, overflow) = offset.addingReportingOverflow(Int64(length))
        guard !overflow else { throw SMBError.invalidArgument }
        if length == 0 { return Data() }
        let manager = try await connectedManager()
        let remotePath = try Self.remotePath(path)
        let flag = SMBCancellationFlag()
        do {
            let data = try await withTaskCancellationHandler {
                try await manager.contents(atPath: remotePath, range: UInt64(offset) ..< UInt64(end)) { _, _ in
                    !flag.isCancelled
                }
            } onCancel: {
                flag.cancel()
            }
            if flag.isCancelled { throw SMBError.cancelled }
            return data
        } catch {
            if flag.isCancelled { throw SMBError.cancelled }
            throw SMBError.map(error)
        }
    }

    /// 下载整文件到 localURL（先写同目录隐藏临时文件，完成后替换目标；失败/取消清理临时文件）。
    ///
    /// - Parameter progress: (已接收字节, 文件总字节) → 是否继续；返回 false 等同取消（抛 .cancelled）。
    ///   只报告已落盘的整块字节 + 当前块内进度；总字节来自 attributesOfItem（服务器未报大小 → .unknown）。
    /// - Note: libsmb2 无法中途打断单次读调用；取消在 4 MiB 分块边界生效。
    func download(
        remotePath: String,
        to localURL: URL,
        progress: (@Sendable (_ bytes: Int64, _ total: Int64) -> Bool)? = nil
    ) async throws {
        if Task.isCancelled { throw SMBError.cancelled }
        let path = try Self.remotePath(remotePath)
        let manager = try await connectedManager()
        let total = try await Self.fileSize(atPath: path, on: manager)

        let tempURL = try Self.makeTemporaryDownloadURL(for: localURL)
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            throw SMBError.unknown("Could not create a temporary download file.")
        }
        let flag = SMBCancellationFlag()
        let context = DownloadContext(manager: manager, path: path, total: total, progress: progress)
        var writer: FileHandle?
        do {
            let handle = try FileHandle(forWritingTo: tempURL)
            writer = handle
            var offset: Int64 = 0
            while offset < total {
                if flag.isCancelled || Task.isCancelled {
                    throw SMBError.cancelled
                }
                let end = min(offset + Self.downloadChunkSize, total)
                let chunk = try await Self.readChunk(
                    from: context,
                    range: offset ..< end,
                    flag: flag
                )
                if flag.isCancelled { throw SMBError.cancelled }
                guard chunk.count == Int(end - offset) else {
                    throw SMBError.ioFailure(EIO)
                }
                try handle.write(contentsOf: chunk)
                offset += Int64(chunk.count)
            }
            try handle.close()
            writer = nil
            try Self.installDownloadedFile(tempURL: tempURL, at: localURL)
        } catch {
            try? writer?.close()
            try? FileManager.default.removeItem(at: tempURL)
            if flag.isCancelled { throw SMBError.cancelled }
            if let smbError = error as? SMBError { throw smbError }
            throw SMBError.map(error)
        }
    }

    // MARK: - 写 / 改名 / 删除（写回用；参数均为相对共享根的明文路径）

    /// 上传本地文件到**不存在的**新路径（AMSMB2 uploadItem 走 O_CREAT|O_EXCL → 目标已存在失败）。
    /// 取消（Task 取消）→ 抛 SMBError.cancelled；调用方负责清理可能残留的半截临时文件。
    func upload(remotePath: String, fileURL: URL) async throws {
        if Task.isCancelled { throw SMBError.cancelled }
        let path = try Self.remotePath(remotePath)
        let manager = try await connectedManager()
        let flag = SMBCancellationFlag()
        do {
            try await withTaskCancellationHandler {
                try await manager.uploadItem(at: fileURL, toPath: path) { _ in
                    !flag.isCancelled && !Task.isCancelled
                }
                if flag.isCancelled || Task.isCancelled { throw SMBError.cancelled }
            } onCancel: {
                flag.cancel()
            }
        } catch {
            if flag.isCancelled || Task.isCancelled { throw SMBError.cancelled }
            if let smbError = error as? SMBError { throw smbError }
            throw SMBError.map(error)
        }
    }

    /// 整文件覆盖已存在的远端文件（降级路径）：先 truncate 到 0，再按块写入。
    /// AMSMB2 append(offset:) 用 O_WRONLY|O_CREAT（FILE_OPEN_IF）可打开已存在文件。
    func overwrite(remotePath: String, fileURL: URL) async throws {
        if Task.isCancelled { throw SMBError.cancelled }
        let path = try Self.remotePath(remotePath)
        let manager = try await connectedManager()
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw SMBError.ioFailure(EIO)
        }
        defer { try? handle.close() }
        var offset: Int64 = 0
        do {
            try await manager.truncateFile(atPath: path, atOffset: 0)
            while true {
                if Task.isCancelled { throw SMBError.cancelled }
                let chunk = try handle.read(upToCount: Int(Self.downloadChunkSize)) ?? Data()
                if chunk.isEmpty { break }
                do {
                    try await manager.append(data: chunk, toPath: path, offset: offset) { _ in
                        !Task.isCancelled
                    }
                } catch {
                    if Task.isCancelled { throw SMBError.cancelled }
                    throw SMBError.map(error)
                }
                offset += Int64(chunk.count)
            }
        } catch {
            if let smbError = error as? SMBError { throw smbError }
            throw SMBError.map(error)
        }
    }

    /// 同共享内改名 / 移动（libsmb2 固定 replace_if_exist = 0 → 目标已存在返回 nameCollision）。
    func move(from remotePath: String, to newRemotePath: String) async throws {
        if Task.isCancelled { throw SMBError.cancelled }
        let fromPath = try Self.remotePath(remotePath)
        let toPath = try Self.remotePath(newRemotePath)
        let manager = try await connectedManager()
        do {
            try await manager.moveItem(atPath: fromPath, toPath: toPath)
        } catch {
            throw SMBError.map(error)
        }
    }

    /// 删除远端文件（临时文件 best-effort 清理用）。
    func delete(remotePath: String) async throws {
        if Task.isCancelled { throw SMBError.cancelled }
        let path = try Self.remotePath(remotePath)
        let manager = try await connectedManager()
        do {
            try await manager.removeFile(atPath: path)
        } catch {
            throw SMBError.map(error)
        }
    }

    // MARK: - 私有：连接

    private func makeManager() throws -> SMB2Manager {
        if let manager { return manager }
        var components = URLComponents()
        components.scheme = "smb"
        components.host = configuration.host
        components.port = configuration.port
        guard let url = components.url else { throw SMBError.invalidAddress }
        let credential = URLCredential(
            user: configuration.isGuest ? "guest" : configuration.username,
            password: configuration.isGuest ? "" : password,
            persistence: .forSession
        )
        guard let manager = SMB2Manager(url: url, domain: configuration.domain, credential: credential) else {
            throw SMBError.invalidAddress
        }
        manager.timeout = configuration.timeout
        self.manager = manager
        return manager
    }

    private func connectShare(_ share: String) async throws {
        let manager = try makeManager()
        if connectedShare == share { return }
        do {
            try await manager.connectShare(name: share, encrypted: configuration.requiresEncryption)
        } catch {
            connectedShare = nil
            throw SMBError.map(error)
        }
        connectedShare = share
    }

    private func connectedManager() async throws -> SMB2Manager {
        let manager = try makeManager()
        if connectedShare == configuration.share, connectedShare != nil { return manager }
        guard let share = configuration.share, !share.isEmpty else { throw SMBError.missingShare }
        try await connectShare(share)
        return manager
    }

    // MARK: - 私有：读块 / 元数据

    private nonisolated static func readChunk(
        from context: DownloadContext,
        range: Range<Int64>,
        flag: SMBCancellationFlag
    ) async throws -> Data {
        do {
            return try await withTaskCancellationHandler {
                try await context.manager.contents(
                    atPath: context.path,
                    range: UInt64(range.lowerBound) ..< UInt64(range.upperBound)
                ) { received, _ in
                    if flag.isCancelled { return false }
                    guard let progress = context.progress else { return true }
                    guard progress(range.lowerBound + received, context.total) else {
                        flag.cancel()
                        return false
                    }
                    return true
                }
            } onCancel: {
                flag.cancel()
            }
        } catch {
            if flag.isCancelled { throw SMBError.cancelled }
            throw SMBError.map(error)
        }
    }

    private nonisolated static func fileSize(atPath path: String, on manager: SMB2Manager) async throws -> Int64 {
        do {
            let attributes = try await manager.attributesOfItem(atPath: path)
            guard let size = int64Value(attributes[.fileSizeKey]) else {
                throw SMBError.unknown("The server did not report the file size.")
            }
            return size
        } catch {
            if let smbError = error as? SMBError { throw smbError }
            throw SMBError.map(error)
        }
    }

    private nonisolated static func entry(from attributes: [URLResourceKey: any Sendable]) -> SMBEntry? {
        guard let name = attributes[.nameKey] as? String,
              !name.isEmpty, name != ".", name != ".."
        else { return nil }
        let isDirectory = boolValue(attributes[.isDirectoryKey])
        let size = isDirectory ? nil : int64Value(attributes[.fileSizeKey])
        let modifiedDate = attributes[.contentModificationDateKey] as? Date
        return SMBEntry(name: name, isDirectory: isDirectory, size: size, modifiedDate: modifiedDate)
    }

    private nonisolated static func int64Value(_ value: (any Sendable)?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let size = value as? Int64 { return size }
        if let size = value as? Int { return Int64(size) }
        return nil
    }

    private nonisolated static func boolValue(_ value: (any Sendable)?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        return false
    }

    private nonisolated static func remotePath(_ path: String) throws -> String {
        do {
            return try SMBAddress.normalizedRelativePath(path)
        } catch {
            throw SMBError.map(error)
        }
    }

    // MARK: - 私有：下载落盘

    private nonisolated static func makeTemporaryDownloadURL(for localURL: URL) throws -> URL {
        let directory = localURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(".\(localURL.lastPathComponent).\(UUID().uuidString).smbpart")
    }

    private nonisolated static func installDownloadedFile(tempURL: URL, at localURL: URL) throws {
        if FileManager.default.fileExists(atPath: localURL.path) {
            _ = try FileManager.default.replaceItemAt(localURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: localURL)
        }
    }
}

extension SMBClient: SMBWriteChannel {}

/// 跨线程取消标记（progress 回调跑在 AMSMB2 自己的队列上，不能直接读 actor 状态）。
private final class SMBCancellationFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        state.withLock { $0 }
    }

    func cancel() {
        state.withLock { $0 = true }
    }
}
