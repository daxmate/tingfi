//
//  WebDAVPlayback.swift
//  TingFi
//
//  远程条目 → Track 的唯一工厂（原在 WebDAVBrowserModel.swift 尾部；2026-12-22 外移，
//  让浏览页模型保持在 600 行结构预算内，行为零变化）。
//

import Foundation

// MARK: - Track 适配（唯一入口）

/// 远程条目 → `Track` 的唯一工厂。**不碰路由判据**：扩展名由文件 URL 决定，
/// 播放引擎照旧走 `PlaybackSourceRoute`。
enum WebDAVPlayback {
    /// 文件名（可带路径）→ 曲名：去扩展名（唯一实现：队列 Track 与入库行初始 title 共用）。
    static func title(fromFileName fileName: String) -> String {
        let name = (fileName as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
    }

    static func makeTrack(
        displayName: String,
        stableID: String,
        fileURL: URL,
        fileSize: Int64?
    ) -> Track {
        let title = WebDAVPlayback.title(fromFileName: displayName)
        return Track(
            id: nil,
            stableId: stableID,
            albumId: nil,
            artistId: nil,
            title: title,
            genre: nil,
            trackNo: nil,
            discNo: nil,
            durationMs: nil,
            sampleRate: nil,
            bitDepth: nil,
            channels: nil,
            path: fileURL.path,
            fileSize: fileSize,
            modificationDate: nil,
            contentHash: nil,
            replaygainTrackGain: nil,
            replaygainAlbumGain: nil,
            replaygainTrackPeak: nil,
            replaygainAlbumPeak: nil,
            hasEmbeddedArt: false,
            replaygainSource: nil,
            replaygainAnalysisState: nil,
            replaygainAnalyzedAt: nil,
            replaygainAlbumAnalysisAt: nil,
            isOffline: nil,
            cueSourcePath: nil,
            cueTrackNo: nil,
            startOffset: nil,
            endOffset: nil
        )
    }
}
