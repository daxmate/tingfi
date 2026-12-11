//
//  MacPlaylistWindowRules.swift
//  TingFi
//
//  macOS 歌单独立窗口（T9）的**纯决策层**（无 SwiftUI / 无数据库，单测直编）。
//
//  三块口径：
//    1. 场景身份：窗口 id + 值类型语义（值是歌单 slug，跨窗口稳定）；
//    2. 刷新决策：.playlistsChanged 可能携带受影响歌单 id 集合 → 决定本窗口要不要重读；
//       载荷缺失/未知一律保守全量刷新（当前唯一 post 点发的是 nil）；
//    3. 顺序与成员计划：拖拽重排 → 单步 reorder 序列（写回既有 reorderPlaylistItems 入口），
//       批量移动 → 源/目标歌单的最终成员。
//
//  为什么单独成文件：TingFiMacTests 是「只编需要的源文件」的逻辑测试包；把决策放进
//  无依赖文件，测试才能覆盖真实实现而不是桩。视图 / 模型只执行这里的结论。
//

import Foundation

/// 歌单窗口显示态（模型据此渲染，不含任何 UI 类型）。
enum MacPlaylistWindowDisplayState: Equatable {
    case loading
    case ready
    /// 歌单已删 / slug 找不到：窗口显示空态 + 关闭提示，不崩。
    case missing
}

/// 一次单步重排（写入既有 DatabaseManager.reorderPlaylistItems 的入参）。
struct MacPlaylistWindowMove: Equatable {
    let from: Int
    let to: Int
}

enum MacPlaylistWindowRules {
    /// WindowGroup 的唯一场景 id（注册点 = TingFiMacApp.swift，调用点 = MacPlaylistWindowOpener）。
    static let windowID = "mac.playlist.window"

    // MARK: - 刷新决策

    /// 从 .playlistsChanged 的 object 解析受影响歌单 id 集合。
    /// nil = 载荷未知 → 订阅方保守全量刷新。
    ///
    /// 当前唯一 post 点发 object: nil；这里预留结构化载荷的解析，便于将来在
    /// **同一个** post 点补载荷时各窗口只刷自己那份（不新增第二个 post 点）。
    static func affectedPlaylistIds(from object: Any?) -> Set<Int64>? {
        switch object {
        case nil:
            return nil
        case let number as NSNumber:
            return [number.int64Value]
        case let ids as [Int64]:
            return Set(ids)
        case let ids as Set<Int64>:
            return ids
        default:
            return nil
        }
    }

    /// 本窗口是否应因这次 .playlistsChanged 重读。
    /// - 载荷未知 / 窗口还没绑到歌单 id → 刷新（宁可多刷，不可漏刷）；
    /// - 载荷为空集视为未知；命中本窗口 id 才刷新。
    static func shouldReload(windowPlaylistId: Int64?, notificationObject: Any?) -> Bool {
        guard let affected = affectedPlaylistIds(from: notificationObject),
              !affected.isEmpty else { return true }
        guard let windowPlaylistId else { return true }
        return affected.contains(windowPlaylistId)
    }

    // MARK: - 排序计划

    /// 拖拽后的新顺序（元素 = 拖拽前的下标）。
    /// 语义与 SwiftUI Array.move(fromOffsets:toOffset:) 一致：
    /// 先按 toOffset 在「移除前」坐标系里定位，扣掉被移走的源下标后再插入。
    static func movedOrder(count: Int, fromOffsets: IndexSet, toOffset: Int) -> [Int] {
        guard count > 0 else { return [] }
        var order = Array(0 ..< count)
        let sources = fromOffsets.filter { $0 >= 0 && $0 < count }.sorted()
        guard !sources.isEmpty else { return order }

        let moving = sources.map { order[$0] }
        for index in sources.reversed() {
            order.remove(at: index)
        }
        let removedBeforeDrop = sources.filter { $0 < toOffset }.count
        let insertion = min(max(toOffset - removedBeforeDrop, 0), order.count)
        order.insert(contentsOf: moving, at: insertion)
        return order
    }

    /// 把「一次多行拖拽」拆成可逐条写回数据库的单步移动序列。
    ///
    /// 数据库只有单步 reorderPlaylistItems(from:to:)（既有存储唯一入口，不新增整表写），
    /// 因此这里生成 from > to 的最少单步序列：按目标顺序从左到右归位，
    /// 每步都把目标元素从右侧拖到当前位。调用方整段包进 performPlaylistMutationBatch
    /// → 仍然只广播一次 .playlistsChanged。
    static func moves(count: Int, fromOffsets: IndexSet, toOffset: Int) -> [MacPlaylistWindowMove] {
        let target = movedOrder(count: count, fromOffsets: fromOffsets, toOffset: toOffset)
        var current = Array(0 ..< count)
        var result: [MacPlaylistWindowMove] = []
        for index in 0 ..< count where current[index] != target[index] {
            guard let source = current.firstIndex(of: target[index]) else { continue }
            result.append(MacPlaylistWindowMove(from: source, to: index))
            let value = current.remove(at: source)
            current.insert(value, at: index)
        }
        return result
    }

    // MARK: - 批量移动计划

    /// 批量移动到另一歌单后的成员：源歌单移走选中项，目标歌单按源顺序追加。
    /// 纯字符串 + 下标（不依赖 Track 类型），重复曲目按位置处理。
    static func batchMove(
        source: [String],
        selectedOffsets: IndexSet,
        target: [String]
    ) -> (source: [String], target: [String]) {
        let selected = selectedOffsets.filter { $0 >= 0 && $0 < source.count }.sorted()
        guard !selected.isEmpty else { return (source, target) }
        let moving = selected.map { source[$0] }
        let selectedSet = Set(selected)
        let remaining = source.enumerated()
            .filter { !selectedSet.contains($0.offset) }
            .map(\.element)
        return (remaining, target + moving)
    }

    // MARK: - 只读兜底

    /// slug → 歌单在快照里的下标；nil = 歌单已删（窗口进入 missing 态）。
    static func resolvedPlaylistIndex(slugs: [String], slug: String) -> Int? {
        slugs.firstIndex(of: slug)
    }
}
