//
//  QueueViewPlans.swift
//  TingFi
//
//  队列 / 歌单视图的**纯决策**：拖排索引、封面预取邻居、歌单封面布局。
//  为什么独立成文件：这些判断原先是视图里的 if 链（同一规则写两遍、边界测不到），
//  抽成 Foundation-only 类型后视图只做「算出来 → 用」，测试直接断言数值 / 枚举。
//  依赖方向：本文件是叶子（只 import Foundation），不反向依赖任何视图。
//
// target: ios-only
//
import Foundation

/// 拖动重排的落点与当前曲索引计划。
/// 为什么在这里：队列面板（QueueManagementView）与歌单详情页（PlaylistDetailScreen）
/// 各自手写过同一段 onMove 索引数学；索引数学的唯一实现在 `QueueReorderMath`（Services），
/// 本类型只给视图一个带边界校验的入口并转调它，不另写第二份算式。
enum QueueMovePlan {
    struct Result: Equatable {
        /// 源项移除后应插入的下标（与 source 同一坐标系：移除前）。
        let movedTo: Int
        /// 移动后应指向同一曲目的 currentIndex。
        let newCurrentIndex: Int
    }

    /// List.onMove 的完整计划（落点 + 当前曲追踪）。
    /// 返回 nil = 本次拖动没有可执行的移动：空队列 / source 越界 / destination 越界 /
    /// 落点与源相同（remove 后原位插回 = 数组不变，原实现也是空操作）。
    static func move(source: Int, destination: Int, currentIndex: Int, count: Int) -> Result? {
        guard let movedTo = insertionIndex(source: source, destination: destination, count: count),
              movedTo != source else { return nil }
        return Result(
            movedTo: movedTo,
            newCurrentIndex: QueueReorderMath.adjustedCurrentIndexAfterMove(
                sourceIndex: source,
                insertAt: movedTo,
                currentIndex: currentIndex
            )
        )
    }

    /// 只要落点、不跟踪播放索引的入口（歌单详情页：曲目顺序与播放队列无关）。
    /// nil = 没有可执行的移动（空列表 / 下标越界 / 落点即原位）。
    static func insertionIndex(source: Int, destination: Int, count: Int) -> Int? {
        // destination 允许等于 count（List 把「拖到末尾」报为 count），
        // 换算后的 movedTo 必须落在 [0, count)。
        guard count > 0,
              source >= 0, source < count,
              destination >= 0, destination <= count else { return nil }
        let movedTo = QueueReorderMath.insertIndex(sourceIndex: source, destination: destination)
        guard movedTo >= 0, movedTo < count else { return nil }
        return movedTo
    }
}

/// 播放页封面预取的左右邻居下标（首尾环绕）。
/// 为什么在这里：原实现是 PlayerView+Artwork 里两段同构 if（getNextTrack / getPreviousTrack），
/// 空队列 / 越界这些边界无法单测；下标数学本身转调 `QueueTargetIndex`（唯一实现，Services），
/// 本类型只补「有没有邻居 / 是否在界内」的判定。
enum QueueNeighbor {
    /// 上一首下标；nil = 没有邻居（空队列 / currentIndex 越界）。
    static func previous(currentIndex: Int, count: Int) -> Int? {
        guard isResolvable(currentIndex: currentIndex, count: count) else { return nil }
        return QueueTargetIndex.previous(queueCount: count, currentIndex: currentIndex)
    }

    /// 下一首下标；nil = 没有邻居（空队列 / currentIndex 越界）。
    static func next(currentIndex: Int, count: Int) -> Int? {
        guard isResolvable(currentIndex: currentIndex, count: count) else { return nil }
        return QueueTargetIndex.next(queueCount: count, currentIndex: currentIndex)
    }

    /// 边界判定（唯一实现）：
    /// - 空队列 → nil（没有邻居）
    /// - currentIndex 越界（负数或 ≥ count）→ nil（不猜；此时也没有确定的当前曲）
    /// - 只有 1 首 → 环绕回到自身（与 `QueueTargetIndex` 及旧实现一致；
    ///   相邻封面的渲染以 count > 1 为门槛，所以显示上等价于「没有邻居」）
    private static func isResolvable(currentIndex: Int, count: Int) -> Bool {
        count > 0 && currentIndex >= 0 && currentIndex < count
    }
}

/// 歌单封面布局判定（详情页大图与列表卡片共用同一套规则）。
/// 为什么在这里：同一段「自定义封面 → ≥4 首 2×2 → 非空单图 → 图标」的优先级
/// 原样写了两遍（PlaylistDetailScreen / PlaylistCardView），改一处忘一处就会两屏不一致。
enum PlaylistCoverLayout {
    /// 判定结果；case 顺序即优先级（custom 最高，empty 兜底）。
    enum Kind: Equatable {
        case custom
        case quad
        case single
        case empty
    }

    /// - Parameters:
    ///   - customCover: 是否已有可用的自定义封面（调用方已解出图片）
    ///   - trackCount: 歌单曲目总数（不是已加载封面数）
    static func decide(customCover: Bool, trackCount: Int) -> Kind {
        if customCover { return .custom }
        if trackCount >= 4 { return .quad }
        if trackCount > 0 { return .single }
        return .empty
    }
}
