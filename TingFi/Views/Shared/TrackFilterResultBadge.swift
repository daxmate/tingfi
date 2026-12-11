import SwiftUI

//
//  TrackFilterResultBadge.swift
//  TingFi
//
//  筛选结果计数徽标（iOS 曲库 / iOS 歌单 / macOS 曲库共用唯一实现）。
//
//  口径：count == nil = 当前没有筛选（不显示）；count 有值 = 筛选生效，
//  显示「筛出 N 首」——**0 首也照常显示**，与筛选空态并存，边界不靠猜。
//  计数由宿主用当前筛选后的曲目数传入（判定仍在 TrackFiltering，本视图不做筛选）。
//

struct TrackFilterResultBadge: View {
    /// nil = 无筛选；0 = 筛出 0 首（仍显示）。
    let count: Int?

    var body: some View {
        if let count {
            Text("filter_result_count".localized(with: count))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .padding(.horizontal, DesignTokens.space8)
                .padding(.vertical, DesignTokens.space2)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
                .accessibilityIdentifier("filterResultCount")
        }
    }
}
