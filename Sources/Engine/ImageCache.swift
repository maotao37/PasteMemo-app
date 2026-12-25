import AppKit
import AVFoundation
import ImageIO

final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    /// 轻量缩略图与小图缓存（列表行缩略图、favicon、视频封面等），后台静默时保留以避免首屏闪烁
    private let cache = NSCache<NSString, NSImage>()
    /// 大尺寸预览图独立缓存（贴边条/瀑布流/预览区/详情页），按物理内存自适应预算并在后台空闲时可安全清空
    private let previewCache = NSCache<NSString, NSImage>()
    /// File-list thumbnails (`fileThumbnail`) get their own cache: a Finder copy can list
    /// thousands of images, and scrolling through them in the shared cache would evict the
    /// list-row thumbnails and previews, which then decode again. Each one is ~10–16 KB.
    private let fileThumbnails = NSCache<NSString, NSImage>()
    /// 系统文件扩展名图标独立缓存，避免挤占解码位图的缓存槽位
    private let iconCache = NSCache<NSString, NSImage>()
    private var previewTasks: [String: Task<Void, Never>] = [:]
    private var thumbnailTasks: [String: Task<Void, Never>] = [:]
    private var videoThumbnailTasks: [String: Task<Void, Never>] = [:]
    private var videoDurations: [String: String] = [:]
    /// Bumped by `invalidate(key:)`; part of every cache key, so a clip whose image bytes were
    /// replaced in place stops hitting its old decoded images. Guarded by `taskQueue`.
    private var keyGenerations: [String: Int] = [:]
    private let taskQueue = DispatchQueue(label: "ImageCache.tasks")
    private let videoMetadataQueue = DispatchQueue(label: "ImageCache.videoMetadata")
    /// 延迟执行空闲缓存裁剪的调度任务，由 `taskQueue` 串行保护
    private var idleTrimWorkItem: DispatchWorkItem?

    /// 解码位图缓存预算配置
    struct CacheBudget: Equatable {
        let thumbnailBytes: Int
        let previewBytes: Int
        let thumbnailCount: Int
        let previewCount: Int
    }

    /// 根据机器物理内存动态给出解码位图预算，避免 8 GB 内存设备长期囤积近百 MB 解码位图
    static func recommendedCacheBudget(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> CacheBudget {
        let gib: UInt64 = 1024 * 1024 * 1024
        if physicalMemoryBytes <= 8 * gib {
            return CacheBudget(
                thumbnailBytes: 8 * 1024 * 1024,
                previewBytes: 20 * 1024 * 1024,
                thumbnailCount: 120,
                previewCount: 40
            )
        } else if physicalMemoryBytes <= 16 * gib {
            return CacheBudget(
                thumbnailBytes: 12 * 1024 * 1024,
                previewBytes: 36 * 1024 * 1024,
                thumbnailCount: 160,
                previewCount: 70
            )
        } else {
            return CacheBudget(
                thumbnailBytes: 12 * 1024 * 1024,
                previewBytes: 52 * 1024 * 1024,
                thumbnailCount: 200,
                previewCount: 100
            )
        }
    }

    private init() {
        let budget = Self.recommendedCacheBudget()
        // 上限按「解码后位图」真实占用计（见 decodedCost），并拆分为轻缩略图与大预览图两档预算
        cache.countLimit = budget.thumbnailCount
        cache.totalCostLimit = budget.thumbnailBytes
        previewCache.countLimit = budget.previewCount
        previewCache.totalCostLimit = budget.previewBytes
        fileThumbnails.countLimit = 300
        fileThumbnails.totalCostLimit = 6 * 1024 * 1024
        iconCache.countLimit = 256
    }

    /// NSCache 的 cost 必须反映「解码后位图」占用（宽×高×4 RGBA），而不是压缩字节，
    /// 否则上限形同虚设、位图无限累积。取位图 rep 的像素数；拿不到再退回点尺寸估算。
    private func decodedCost(_ image: NSImage) -> Int {
        var maxPixels = 0
        for rep in image.representations {
            let p = rep.pixelsWide * rep.pixelsHigh
            if p > 0 { maxPixels = max(maxPixels, p) }
        }
        if maxPixels == 0 {
            maxPixels = Int(image.size.width.rounded()) * Int(image.size.height.rounded())
        }
        return max(1, maxPixels) * 4
    }

    /// 根据缩略图边长决定落入轻缩略图池还是大预览池，避免大尺寸过渡缩略图在空闲时无法被回收
    private func thumbnailStore(for size: CGFloat) -> NSCache<NSString, NSImage> {
        size >= 160 ? previewCache : cache
    }

    func thumbnail(for data: Data, key: String, size: CGFloat = 36) -> NSImage? {
        let cacheKey = thumbnailCacheKey(for: key, size: size)
        let store = thumbnailStore(for: size)
        if let cached = store.object(forKey: cacheKey) { return cached }

        // 优先由 ImageIO 直接按目标像素等比采样，避免再经 NSImage.lockFocus() 二次光栅化产生多余的 CG Raster Data
        let thumb: NSImage
        if let downsampled = downsample(data: data, maxPixelSize: size * 2) {
            thumb = downsampled
        } else if let fallback = NSImage(data: data) {
            thumb = resize(fallback, to: size)
        } else {
            return nil
        }
        store.setObject(thumb, forKey: cacheKey, cost: decodedCost(thumb))
        return thumb
    }

    func cachedThumbnail(for key: String, size: CGFloat) -> NSImage? {
        thumbnailStore(for: size).object(forKey: thumbnailCacheKey(for: key, size: size))
    }

    /// Small thumbnail of an image file for a file-list row (the multi-file preview). ImageIO
    /// takes the file's embedded thumbnail when it has one and otherwise decodes at a reduced
    /// size — the full image is never loaded. Call off the main thread; the row peeks with
    /// `cachedFileThumbnail` first and shows the file icon until this returns.
    func fileThumbnail(forPath path: String, size: CGFloat) -> NSImage? {
        let cacheKey = fileThumbnailCacheKey(forPath: path, size: size)
        if let cached = fileThumbnails.object(forKey: cacheKey) { return cached }
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size * 2,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let thumb = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
        fileThumbnails.setObject(thumb, forKey: cacheKey, cost: decodedCost(thumb))
        return thumb
    }

    func cachedFileThumbnail(forPath path: String, size: CGFloat) -> NSImage? {
        fileThumbnails.object(forKey: fileThumbnailCacheKey(forPath: path, size: size))
    }

    private func fileThumbnailCacheKey(forPath path: String, size: CGFloat) -> NSString {
        "filethumb_\(Int(size))_\(path)" as NSString
    }

    /// 把 malloc 已释放但还没还给系统的页主动归还（解码大量图片后的高水位脏页）。
    /// 只动 freed 内存、不碰活对象，安全；放后台线程跑，避免任何主线程卡顿。
    /// 调用时机：浏览结束（关快捷面板 / 离开瀑布流）这类「刚产生过解码峰值」的点。
    nonisolated func reclaimFreedMemory() {
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(malloc_default_zone(), 0)
        }
    }

    /// 立即清空可再生的大图预览与文件列表缩略图缓存，保留轻量列表小图，并归还 malloc 空闲页
    nonisolated func trimIdleCachesNow() {
        previewCache.removeAllObjects()
        fileThumbnails.removeAllObjects()
        reclaimFreedMemory()
    }

    /// 安排后台静默期后的缓存瘦身：关闭面板或主窗口后若一段时间内未再次打开，主动释放大图位图
    /// - Parameters:
    ///   - delaySeconds: 延迟秒数，给连续快速呼出留出缓冲期避免反复解码
    ///   - shouldTrim: 真正执行前的二次确认回调（返回 false 则跳过，例如面板或主窗口此刻已重新可见）
    nonisolated func scheduleIdleMemoryTrim(
        delaySeconds: TimeInterval = 12,
        shouldTrim: (@Sendable () async -> Bool)? = nil
    ) {
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let shouldTrim {
                Task { @Sendable [weak self] in
                    guard let self, await shouldTrim() else { return }
                    self.trimIdleCachesNow()
                }
            } else {
                self.trimIdleCachesNow()
            }
        }
        taskQueue.sync {
            idleTrimWorkItem?.cancel()
            idleTrimWorkItem = workItem
        }
        let delay = max(0, delaySeconds)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// 取消尚未触发的空闲缓存瘦身（面板或主窗口重新打开时调用）
    nonisolated func cancelIdleMemoryTrim() {
        taskQueue.sync {
            idleTrimWorkItem?.cancel()
            idleTrimWorkItem = nil
        }
    }

    func cachedPreview(for key: String, maxDimension: CGFloat) -> NSImage? {
        previewCache.object(forKey: previewCacheKey(for: key, maxDimension: maxDimension))
    }

    func preview(for data: Data, key: String, maxDimension: CGFloat) -> NSImage? {
        let cacheKey = previewCacheKey(for: key, maxDimension: maxDimension)
        if let cached = previewCache.object(forKey: cacheKey) { return cached }

        guard let image = downsample(data: data, maxPixelSize: maxDimension * 2) ?? NSImage(data: data) else {
            return nil
        }
        previewCache.setObject(image, forKey: cacheKey, cost: decodedCost(image))
        return image
    }

    func previewTask(for data: Data, key: String, maxDimension: CGFloat) -> Task<Void, Never> {
        let cacheKey = previewCacheKey(for: key, maxDimension: maxDimension)
        let taskKey = cacheKey as String
        if previewCache.object(forKey: cacheKey) != nil { return Task {} }

        return taskQueue.sync {
            if let existing = previewTasks[taskKey] { return existing }
            let task = Task<Void, Never> { @Sendable [weak self] in
                guard let self else { return }
                _ = self.preview(for: data, key: key, maxDimension: maxDimension)
                self.removeTask(for: taskKey, from: \.previewTasks)
            }
            previewTasks[taskKey] = task
            return task
        }
    }

    func preview(forFileAt url: URL, key: String, maxDimension: CGFloat) -> NSImage? {
        let cacheKey = previewCacheKey(for: key, maxDimension: maxDimension)
        if let cached = previewCache.object(forKey: cacheKey) { return cached }

        // Downsample from the file URL. Reading Data(contentsOf:) first retains the
        // full source alongside the decoded bitmap and can spike hundreds of MB for
        // RAW/TIFF screenshots even though the UI only needs a screen-sized preview.
        guard let image = downsample(fileAt: url, maxPixelSize: maxDimension * 2) else {
            return nil
        }
        previewCache.setObject(image, forKey: cacheKey, cost: decodedCost(image))
        return image
    }

    func previewTask(forFileAt url: URL, key: String, maxDimension: CGFloat) -> Task<Void, Never> {
        let cacheKey = previewCacheKey(for: key, maxDimension: maxDimension)
        let taskKey = "filepreview_\(cacheKey)" as String
        if previewCache.object(forKey: cacheKey) != nil { return Task {} }

        return taskQueue.sync {
            if let existing = previewTasks[taskKey] { return existing }
            let task = Task<Void, Never> { @Sendable [weak self] in
                guard let self else { return }
                _ = self.preview(forFileAt: url, key: key, maxDimension: maxDimension)
                self.removeTask(for: taskKey, from: \.previewTasks)
            }
            previewTasks[taskKey] = task
            return task
        }
    }

    func thumbnailTask(for data: Data, key: String, size: CGFloat) -> Task<Void, Never> {
        let cacheKey = thumbnailCacheKey(for: key, size: size)
        let taskKey = cacheKey as String
        if thumbnailStore(for: size).object(forKey: cacheKey) != nil { return Task {} }

        return taskQueue.sync {
            if let existing = thumbnailTasks[taskKey] { return existing }
            let task = Task<Void, Never> { @Sendable [weak self] in
                guard let self else { return }
                _ = self.thumbnail(for: data, key: key, size: size)
                self.removeTask(for: taskKey, from: \.thumbnailTasks)
            }
            thumbnailTasks[taskKey] = task
            return task
        }
    }

    func cachedVideoDuration(forPath path: String) -> String? {
        videoMetadataQueue.sync {
            videoDurations[path]
        }
    }

    func videoThumbnailTask(forPath path: String) -> Task<Void, Never> {
        if videoThumbnail(forPath: path) != nil, cachedVideoDuration(forPath: path) != nil {
            return Task {}
        }

        return taskQueue.sync {
            if let existing = videoThumbnailTasks[path] { return existing }
            let task = Task<Void, Never> { @Sendable [weak self, path] in
                guard let self else { return }
                guard FileManager.default.fileExists(atPath: path) else {
                    self.removeTask(for: path, from: \.videoThumbnailTasks)
                    return
                }

                let url = URL(fileURLWithPath: path)
                let asset = AVURLAsset(url: url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 800, height: 800)

                if let result = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)) {
                    let cgImage = result.image
                    let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    self.setVideoThumbnail(image, forPath: path)
                }

                if let seconds = try? await CMTimeGetSeconds(asset.load(.duration)) {
                    self.setVideoDuration(Self.formatDuration(seconds), forPath: path)
                }

                self.removeTask(for: path, from: \.videoThumbnailTasks)
            }
            videoThumbnailTasks[path] = task
            return task
        }
    }

    private func setVideoDuration(_ duration: String, forPath path: String) {
        videoMetadataQueue.sync {
            videoDurations[path] = duration
        }
    }

    private func removeTask(
        for key: String,
        from keyPath: ReferenceWritableKeyPath<ImageCache, [String: Task<Void, Never>]>
    ) {
        _ = taskQueue.sync {
            self[keyPath: keyPath].removeValue(forKey: key)
        }
    }

    func imageDimensions(for data: Data) -> NSSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return Self.dimensions(from: source)
    }

    /// Read pixel dimensions straight from a file URL without decoding the
    /// whole image. Used for file-backed clips so the property panel shows
    /// the original's pixel size, not the stored thumbnail's.
    func imageDimensions(at url: URL) -> NSSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return Self.dimensions(from: source)
    }

    private static func dimensions(from source: CGImageSource) -> NSSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }
        return NSSize(width: width, height: height)
    }

    func favicon(for data: Data, key: String) -> NSImage? {
        let cacheKey = "fav_\(key)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        guard let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: cacheKey, cost: decodedCost(img))
        return img
    }

    func fileIcon(forPath path: String) -> NSImage {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let keyString: String
        if ext.isEmpty || ext == "app" {
            keyString = "file_path_\(path)"
        } else {
            // 同扩展名文件复用系统图标，减少 Launch Services 重复查询与缓存膨胀
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                keyString = "file_path_\(path)"
            } else {
                keyString = "file_ext_\(ext)"
            }
        }
        let cacheKey = keyString as NSString
        if let cached = iconCache.object(forKey: cacheKey) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        iconCache.setObject(icon, forKey: cacheKey, cost: 1024)
        return icon
    }

    func videoThumbnail(forPath path: String) -> NSImage? {
        let cacheKey = "video_\(path)" as NSString
        return cache.object(forKey: cacheKey)
    }

    func setVideoThumbnail(_ image: NSImage, forPath path: String) {
        let cacheKey = "video_\(path)" as NSString
        cache.setObject(image, forKey: cacheKey, cost: decodedCost(image))
    }

    /// Forget the decoded thumbnails and previews of `key` (a clip whose `imageData` changed).
    /// The old entries simply stop matching and age out of the NSCache.
    func invalidate(key: String) {
        taskQueue.sync { keyGenerations[key, default: 0] += 1 }
    }

    private func generation(of key: String) -> Int {
        taskQueue.sync { keyGenerations[key] ?? 0 }
    }

    private func previewCacheKey(for key: String, maxDimension: CGFloat) -> NSString {
        "preview_\(key)_\(generation(of: key))_\(Int(maxDimension))" as NSString
    }

    private func thumbnailCacheKey(for key: String, size: CGFloat) -> NSString {
        "thumb_\(key)_\(generation(of: key))_\(Int(size))" as NSString
    }

    private static func formatDuration(_ seconds: Float64) -> String {
        guard seconds.isFinite, seconds > 0 else { return "" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    private func downsample(data: Data, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        return downsample(source: source, maxPixelSize: maxPixelSize)
    }

    private func downsample(fileAt url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            return nil
        }

        return downsample(source: source, maxPixelSize: maxPixelSize)
    }

    private func downsample(source: CGImageSource, maxPixelSize: CGFloat) -> NSImage? {

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded(.up)))
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
    }

    private func resize(_ image: NSImage, to maxDimension: CGFloat) -> NSImage {
        let original = image.size
        guard original.width > 0, original.height > 0 else { return image }
        let scale = min(maxDimension * 2 / original.width, maxDimension * 2 / original.height)
        let targetSize = NSSize(width: original.width * scale, height: original.height * scale)
        let newImage = NSImage(size: targetSize)
        newImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: targetSize),
                   from: NSRect(origin: .zero, size: original),
                   operation: .copy, fraction: 1.0)
        newImage.unlockFocus()
        return newImage
    }
}

extension ClipItem {
    /// For a multi-image file clip, the thumbnail its list row has already decoded (its stored
    /// thumbnail is the first file's) — a cache lookup only, nil when the row hasn't drawn it.
    /// Doesn't touch `imageData`: no blob load, and safe on a clip that's just been deleted.
    @MainActor
    var listThumbnailOfFirstFile: NSImage? {
        guard contentType == .image else { return nil }
        return ImageCache.shared.cachedThumbnail(for: itemID, size: 36)
    }
}
