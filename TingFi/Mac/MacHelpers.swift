//
//  MacHelpers.swift
//  TingFi
//
//  Shared helpers for the macOS UI (TingFiMac target only).
//

import AppKit
import Foundation
import UniformTypeIdentifiers

enum MacTimeFormat {
    /// "m:ss" — matches the iOS player label format.
    static func format(_ time: TimeInterval) -> String {
        let safeTime = time.isFinite ? max(0, time) : 0
        let minutes = Int(safeTime) / 60
        let seconds = Int(safeTime) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

extension NSItemProvider {
    /// 把拖入的 fileURL provider 异步解出本地 URL（Finder 文件拖拽走
    /// public.file-url，值为 NSURL/Data 两种形态都可能，双兼容）。
    ///
    /// nonisolated(nonsending)：provider 是主线程拖放回调交来的非 Sendable 对象；
    /// 本方法只是注册 completion 后挂起等 continuation，不跨执行器，标成 nonsending
    /// 后就不再需要把 provider「送」到并发执行器（Swift 6 的 sending 检查）。
    nonisolated(nonsending) func loadFileURL() async -> URL? {
        // provider 不是 Sendable：在进入 completion 前取好诊断字段（纯值类型）。
        let typeIdentifiers = registeredTypeIdentifiers
        return await withCheckedContinuation { continuation in
            loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                // 显式解包：直接把 `(any NSSecureCoding)?` 传给 Any 参数会触发隐式强转警告。
                var resolved: URL?
                if let item {
                    resolved = MacDropURLResolver.resolve(item: item)
                }
                if let resolved {
                    continuation.resume(returning: resolved)
                } else {
                    // 解析不出时留证据：item 实际类型 + provider 声明的类型，供 scan.log 定位。
                    let itemType = item.map { String(describing: type(of: $0)) } ?? "nil"
                    let errorText = error?.localizedDescription ?? "none"
                    MacScanLogger.log(
                        "drop: unresolved provider itemType=\(itemType) registeredTypes=\(typeIdentifiers) error=\(errorText)"
                    )
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

// Track is shared Core (Equatable only). The macOS table/list views need
// Identifiable + Hashable; the conformance lives here so the iOS target is
// untouched. Track already exposes `id: Int64?`, which satisfies Identifiable.
extension Track: Identifiable, Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(stableId)
    }
}

/// Table row wrapper with a non-optional identity.
///
/// `Track.id` is an optional database primary key (`Int64?`); using it as the
/// `Table` element identity breaks SwiftUI's selection mechanism on macOS
/// (rows never highlight on click and the double-click primary action never
/// fires). Every other list in the codebase uses the non-optional `stableId`
/// (`ForEach(..., id: \.stableId)` / `List(..., id: \.stableId)`) — this
/// wrapper does the same for `Table`.
struct MacTrackRow: Identifiable, Hashable {
    let id: String
    let track: Track

    static func == (lhs: MacTrackRow, rhs: MacTrackRow) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
