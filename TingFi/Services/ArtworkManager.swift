//
//  ArtworkManager.swift
//  TingFi
//
//  Manages album artwork extraction and caching
//
//  核心：封面加载/决策（数据源选择、内存缓存读取）。
//  拆分见 ArtworkCache.swift（plist/磁盘缓存）与 ArtworkExtraction.swift（内嵌封面提取）。
//

import Foundation
import Observation
#if os(iOS)
    import UIKit
    typealias ArtworkImage = UIImage
#else
    import AppKit
    typealias ArtworkImage = NSImage
#endif

/// 封面加载 / 缓存（iOS + macOS 共用）。
/// 2026-09-20 批 6-5：`ObservableObject` → `@Observable`；本类**迁移前就没有任何 `@Published`**
/// （视图侧 0 处读属性、全仓 0 处订阅）⇒ 全部存储属性保持不被追踪（`@ObservationIgnored`），
/// 刷新语义逐字不变；视图侧改由 `AppServices` 容器取（判据＝「视图侧是否读属性」）。
@MainActor
@Observable
class ArtworkManager {
    static let shared = ArtworkManager()

    // Memory cache for quick access
    @ObservationIgnored let memoryCache = NSCache<NSString, ArtworkImage>()
    // Small row/grid-sized artwork, keyed by "\(stableId)-\(pixelSize)"
    @ObservationIgnored let thumbnailCache = NSCache<NSString, ArtworkImage>()
    @ObservationIgnored var cachedTrackIds: Set<String> = []
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []

    // Persistent disk cache directory
    @ObservationIgnored let diskCacheURL: URL

    // Mapping file URL (maps track.stableId -> artwork hash)
    @ObservationIgnored let mappingFileURL: URL

    /// 改名前的旧位置（`Documents/ArtworkMapping.plist` 与 v1 的 `Documents/Artwork/…`）——
    /// **只读兼容**：一次性迁移器还没跑到时（或搬迁失败时）仍能读到用户既有的映射表，
    /// 写入一律落新位置（`mappingFileURL`）。
    @ObservationIgnored let legacyMappingFileURLs: [URL]

    /// 映射表文件名（唯一常量在 `LibraryRoot.artworkMappingFileName`，别处不写字面量）。
    static let mappingFileName = LibraryRoot.artworkMappingFileName

    // In-memory mapping cache
    @ObservationIgnored var artworkMapping: [String: String] = [:]

    /// 映射表某处**存在但读不出来**（解析失败）= 映射内容未知。
    /// 只由 `loadMapping()`（`ArtworkCache.swift`，跨文件扩展）写入；
    /// 清理路径据此 fail-safe（未知 ≠ 空，见 `shouldPruneArtworkCache`）。
    @ObservationIgnored var mappingUnreadable = false

    // MARK: - 内存缓存上限（2026-12-07 下调）

    /// 全尺寸封面内存缓存的字节上限（NSCache 的 cost 口径 = 解码后像素字节）。
    ///
    /// 2026-12-07 真机取证（xhome Release，带栈实例归因）：切歌时 CG raster 每次涨约 4MB，
    /// footprint 台阶式上涨 139 → 167 → 199MB；`DefaultPurgeableMallocZone` 里 9 块共 20.5MB
    /// 全是 4112KB（1024²×4 + 块头）级别的全尺寸封面位图 ⇒ 旧上限 24MB 允许留 6 张 1024px。
    /// 现降至 8MB ≈ 2 张 768px（768²×4 ≈ 2.25MB）。
    /// 注意：上限 ≠ 已占用；本批同时把解码尺寸降到 768（见 `ArtworkCache.maxFullArtworkPixelSize`），
    /// 两处一起改才真正削掉这些台阶。
    static let memoryCacheCostLimit = 8 * 1024 * 1024
    /// 列表/网格缩略图内存缓存的字节上限（12MB → 6MB，2026-12-07 同批下调）。
    static let thumbnailCacheCostLimit = 6 * 1024 * 1024
    /// 全尺寸封面缓存的条数上限（150 → 24，与 8MB cost 上限一起兜底）。
    static let memoryCacheCountLimit = 24
    /// 缩略图缓存的条数上限（400 → 200）。
    static let thumbnailCacheCountLimit = 200

    private init() {
        // Create artwork cache directory
        // 2026-09-22 隐藏布局：封面缓存与映射索引统一收进隐藏根
        // （iOS = `Documents/.qqplayer/artwork/`；macOS 保持现状 `Documents/Artwork/`）。
        let artworkURL = LibraryRoot.artworkDirectoryURL()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(LibraryRoot.artworkDirectoryName, isDirectory: true)
        diskCacheURL = artworkURL
        mappingFileURL = artworkURL.appendingPathComponent(Self.mappingFileName)
        legacyMappingFileURLs = LibraryRoot.legacyArtworkMappingFileURLs()

        memoryCache.countLimit = Self.memoryCacheCountLimit
        memoryCache.totalCostLimit = Self.memoryCacheCostLimit
        thumbnailCache.countLimit = Self.thumbnailCacheCountLimit
        thumbnailCache.totalCostLimit = Self.thumbnailCacheCostLimit

        // Create directory if needed
        try? FileManager.default.createDirectory(at: diskCacheURL, withIntermediateDirectories: true)

        // Load mapping
        loadMapping()

        let notificationCenter = NotificationCenter.default
        #if os(iOS)
            notificationObservers.append(
                notificationCenter.addObserver(
                    forName: UIApplication.didReceiveMemoryWarningNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.clearCache()
                        self?.flushMappingIfDirty()
                    }
                }
            )
            notificationObservers.append(
                notificationCenter.addObserver(
                    forName: UIApplication.didEnterBackgroundNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.clearCache()
                        self?.flushMappingIfDirty()
                    }
                }
            )
        #endif

        AppLog.info(.general, "📁 ArtworkManager initialized - Disk cache: \(diskCacheURL.path)")
    }

    // Mapping persistence is debounced: updateMapping runs on the main actor
    // for every newly-cached artwork, and rewriting the whole plist per call
    // was a synchronous main-thread IO storm on the first scroll (audit). A
    // dirty flag plus one coalescing task writes at most every 500ms.
    @ObservationIgnored var mappingDirty = false
    @ObservationIgnored var mappingSaveTask: Task<Void, Never>?

    func clearCache() {
        memoryCache.removeAllObjects()
        thumbnailCache.removeAllObjects()
        cachedTrackIds.removeAll()
        AppLog.info(.general, "🗑️ ArtworkManager memory cache cleared")
    }

    func forceRefreshArtwork(for track: Track) async -> ArtworkImage? {
        // Remove from memory cache and mapping to force re-extraction
        memoryCache.removeObject(forKey: track.stableId as NSString)
        // Thumbnail keys are size-suffixed and NSCache can't enumerate, so drop them all
        thumbnailCache.removeAllObjects()
        cachedTrackIds.remove(track.stableId)

        // Note: We don't delete the actual artwork file as other tracks might use it
        // Just remove the mapping for this track
        artworkMapping.removeValue(forKey: track.stableId)
        saveMapping()

        AppLog.info(.general, "🔄 Force refreshing artwork for: \(track.title)")
        if TrackSourceRules.isNetwork(source: track.source) {
            await RemoteEmbeddedArtworkService.shared.invalidate(stableId: track.stableId)
        }
        let refreshed = await getArtwork(for: track)
        // 已显示的缩略图/卡片用 .task(id: stableId) 缓存，stableId 不变不会自动重载；
        // 发通知让正在展示该曲目封面的视图重拉（2026-09-06 刮削保存封面后不刷新修复）
        NotificationCenter.default.post(
            name: .tingfiArtworkRefreshed,
            object: track.stableId
        )
        return refreshed
    }

    /// 封面来源（2026-11-19）：发布日志要能看出这张图是内存命中、磁盘命中还是现场解包，
    /// 真机排查 CarPlay 空白时按这行区分「没图」还是「图来晚了」。
    enum ArtworkLoadSource: String {
        case memory
        case disk
        case extract
    }

    /// 带来源的封面加载：与 `getArtwork(for:)` 同一条链路，只是把命中层级带出来。
    func getArtworkDetail(for track: Track) async -> (image: ArtworkImage, source: ArtworkLoadSource)? {
        // 1. Check memory cache first (fastest)
        if let cachedImage = memoryCache.object(forKey: track.stableId as NSString) {
            return (cachedImage, .memory)
        }

        // 2. Check disk cache (fast)
        if let diskImage = await loadFromDiskCache(stableId: track.stableId) {
            // Store in memory cache for next time
            cacheImage(diskImage, for: track.stableId)
            return (diskImage, .disk)
        }

        // 3. Extract from audio file and cache (slow - should be rare after indexing)
        // 路径必须经 `LibraryRoot`（存储形态 → 绝对 URL 的唯一入口）：2026-09-22 曲库
        // 文件夹化后 `track.path` 存的是**相对 Music 根**的相对路径，raw
        // `URL(fileURLWithPath:)` 会按 cwd 拼成不存在的路径 ⇒ 解包必失败 ⇒ 磁盘缓存
        // 永远写不进去（实测：日志只有 PlayerEngine 的回落解包，`Documents/Artwork/` 恒空）。
        let extracted: ArtworkImage?
        if TrackSourceRules.isNetwork(source: track.source) {
            // 网络曲目：本地缓存存在则本地解包（离线可用），否则读远端内嵌封面（只读标签字节）。
            extracted = await networkExtractedArtwork(for: track)
        } else {
            let fileURL = LibraryRoot.absoluteURL(forStoredPath: track.path)
            extracted = await extractArtwork(from: fileURL)
        }
        if let extracted {
            let image = await Self.downsampledOffMain(extracted, maxPixelSize: Self.maxFullArtworkPixelSize)
            // Store in both caches
            cacheImage(image, for: track.stableId)
            await saveToDiskCache(image: image, stableId: track.stableId)
            return (image, .extract)
        }

        return nil
    }

    /// 网络曲目封面解包：本地缓存文件存在 → 既有本地解包；否则远端内嵌封面服务。
    private func networkExtractedArtwork(for track: Track) async -> ArtworkImage? {
        let fileURL = LibraryRoot.absoluteURL(forStoredPath: track.path)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return await extractArtwork(from: fileURL)
        }
        if let cachedURL = WebDAVTrackLocator.auxiliaryLocalURL(for: track),
           FileManager.default.fileExists(atPath: cachedURL.path) {
            return await extractArtwork(from: cachedURL)
        }
        return await RemoteEmbeddedArtworkService.shared.artwork(for: track)
    }

    func getArtwork(for track: Track) async -> ArtworkImage? {
        await getArtworkDetail(for: track)?.image
    }

    /// Small artwork for list rows and grid cells. Decoding and holding these
    /// instead of full-size art keeps scrolling smooth and memory low.
    func getThumbnail(for track: Track, maxPixelSize: CGFloat = 160) async -> ArtworkImage? {
        let key = "\(track.stableId)-\(Int(maxPixelSize))" as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }

        // Fast path: downsample straight from the disk cache file
        if let artworkHash = artworkMapping[track.stableId],
           let thumbnail = await loadThumbnailFromDisk(artworkHash: artworkHash, maxPixelSize: maxPixelSize) {
            storeThumbnail(thumbnail, forKey: key)
            return thumbnail
        }

        // Slow path: full pipeline (extracts and fills the disk cache), then shrink
        guard let fullImage = await getArtwork(for: track) else { return nil }
        let thumbnail = await Self.downsampledOffMain(fullImage, maxPixelSize: maxPixelSize)
        storeThumbnail(thumbnail, forKey: key)
        return thumbnail
    }

    func updateVisibleArtworkWindow(visibleTrackIds: [String], prefetchTrackIds: [String] = []) {
        let keepTrackIds = Set(visibleTrackIds + prefetchTrackIds)
        guard !keepTrackIds.isEmpty else {
            clearCache()
            return
        }

        let staleTrackIds = cachedTrackIds.subtracting(keepTrackIds)
        for staleTrackId in staleTrackIds {
            memoryCache.removeObject(forKey: staleTrackId as NSString)
            cachedTrackIds.remove(staleTrackId)
        }
    }

    private func cacheImage(_ image: ArtworkImage, for stableId: String) {
        #if os(iOS)
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? Int(image.size.width * image.size.height * 4)
        #else
            let cost = Int(image.size.width * image.size.height * 4)
        #endif
        memoryCache.setObject(image, forKey: stableId as NSString, cost: max(cost, 1))
        cachedTrackIds.insert(stableId)
    }

    // MARK: - 缩略图缓存 cost（2026-12-06）

    /// 缩略图入缓存的**唯一入口**：cost = 解码后像素字节数。
    /// 背景：此前两处 `setObject(_:forKey:)` 不传 cost ⇒ `thumbnailCache.totalCostLimit`
    /// （30MB）形同虚设，只剩 `countLimit`（600）生效；补上 cost 后超限才真按字节淘汰。
    func storeThumbnail(_ image: ArtworkImage, forKey key: NSString) {
        Self.store(image, in: thumbnailCache, forKey: key)
    }

    /// 插入实现（静态形式：缓存可注入，单测能锁住「携带的 cost」口径）。
    /// 返回实际写入的 cost，便于测试断言。
    @discardableResult
    nonisolated static func store(
        _ image: ArtworkImage,
        in cache: NSCache<NSString, ArtworkImage>,
        forKey key: NSString
    ) -> Int {
        let cost = decodedByteCost(of: image)
        cache.setObject(image, forKey: key, cost: cost)
        return cost
    }

    /// 解码后像素字节数（NSCache 的 cost 口径，近似真实占用）：
    /// · iOS：`UIImage.cgImage` 的 `bytesPerRow × height` 就是解码缓冲大小，直接采用；
    ///   无 CGImage（CIImage 后端）时回落 `size × scale` 的平方 × 4。
    /// · macOS：`NSImage.size` 是**点**不是像素 ⇒ 先取 CGImage（像素尺寸）；
    ///   取不到才回落点尺寸 × 4（偏小，仅保证不为 0）。
    nonisolated static func decodedByteCost(of image: ArtworkImage) -> Int {
        #if os(iOS)
            if let cg = image.cgImage {
                return max(cg.bytesPerRow * cg.height, 1)
            }
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            return max(Int(pixels * 4), 1)
        #else
            var rect = CGRect(origin: .zero, size: image.size)
            if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                return max(cg.bytesPerRow * cg.height, 1)
            }
            return max(Int(image.size.width * image.size.height * 4), 1)
        #endif
    }
}
