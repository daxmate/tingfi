//
//  LibraryAudioFormats.swift
//  TingFi
//
//  曲库可收录音频扩展名的**唯一事实源**（2026-12-11 从 SettingsModels 拆出）。
//  拆出的理由：WebDAVPath 需要这份白名单，而 SettingsModels 依赖大量 App 级设置类型
//  （Mac 测试 target 无法只带一个文件）；单一事实源不变，只是文件边界更小。
//

import Foundation

/// 曲库可收录的音频扩展名（单一事实源）。
///
/// web 版（对齐对象）有 7 种（.mp3/.flac/.m4a/.wav/.ogg/.aac/.opus），但
/// Swift 原生端播放引擎额外支持 Opus/OGG/DSD/APE（SFBAudioEngine，macOS/iOS），
/// 故收录全集为 10 种 = web 7 种 + dsf/dff + ape。默认全选 = 与历史行为一致
/// （2026-09-02 前硬编码过滤列表），用户可自行取消个别格式。
enum LibraryAudioFormats {
    /// 全部受支持扩展名（小写、不带点），顺序即设置页 chips 显示顺序
    /// ape（Monkey's Audio）自 2026-12-08 起收录：SFBAudioEngine 内置
    /// CXXMonkeysAudio 解码（走解码路由），无需新依赖。
    static let allSupported: [String] = ["mp3", "flac", "m4a", "wav", "ogg", "aac", "opus", "dsf", "dff", "ape"]

    /// 设置未配置（首次启动/旧数据）时的默认启用集 = 全部
    static let defaultEnabled: [String] = allSupported

    /// 某路径是否属于当前启用收录格式（按扩展名，小写比较）。
    static func isEnabled(path: String, enabled: [String]) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return enabled.contains(ext)
    }
}
