import AppKit
import Foundation
import HoldVCore
import ImageIO
import UniformTypeIdentifiers

/// Zero-blocking LRU asset cache.
/// - Synchronous lookup methods (`cached*`) hit in-memory `NSCache` in ~50ns and NEVER touch disk.
/// - Async load methods decode & pre-scale off the main thread via `BackgroundMediaDecoder` so
///   120fps scrolling never drops a single frame.
final class AssetCache {
    static let shared = AssetCache()

    private let appIconCache = NSCache<NSString, NSImage>()
    private let fileIconCache = NSCache<NSString, NSImage>()
    private let imageCache = NSCache<NSString, NSImage>()
    private var missingAppBundleIDs: Set<String> = []

    private init() {
        appIconCache.countLimit = 160
        appIconCache.totalCostLimit = 8 * 1024 * 1024
        fileIconCache.countLimit = 300
        fileIconCache.totalCostLimit = 12 * 1024 * 1024
        imageCache.countLimit = 220
        imageCache.totalCostLimit = 64 * 1024 * 1024
    }

    private static func byteCost(for cgImage: CGImage) -> Int {
        max(1, cgImage.bytesPerRow * cgImage.height)
    }

    private static func estimatedByteCost(for image: NSImage, fallbackPixels: Int = 24) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
        }
        let w = max(Int(image.size.width), fallbackPixels)
        let h = max(Int(image.size.height), fallbackPixels)
        return max(1, w * h * 4)
    }

    private func recordMissingAppBundleID(_ bundleID: String) {
        if missingAppBundleIDs.count >= 256 {
            missingAppBundleIDs.removeAll(keepingCapacity: true)
        }
        missingAppBundleIDs.insert(bundleID)
    }

    // MARK: - App Icons

    /// Zero-I/O cache-only lookup (~50ns). Never invokes LaunchServices IPC on the main actor.
    func cachedAppIcon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return appIconCache.object(forKey: bundleID as NSString)
    }

    func appIcon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = appIconCache.object(forKey: key) {
            return cached
        }
        if missingAppBundleIDs.contains(bundleID) {
            return nil
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            recordMissingAppBundleID(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 24, height: 24)
        appIconCache.setObject(icon, forKey: key, cost: Self.estimatedByteCost(for: icon))
        return icon
    }

    /// Loads an app icon asynchronously without stalling scroll or animation frames.
    func loadAppIconAsync(forBundleID bundleID: String?) async -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = appIconCache.object(forKey: key) {
            return cached
        }
        if missingAppBundleIDs.contains(bundleID) {
            return nil
        }
        let resolved = await Self.resolveApplicationPathsOffMain(bundleIDs: [bundleID])
        guard let path = resolved.first?.1 else {
            recordMissingAppBundleID(bundleID)
            return nil
        }
        if let cached = appIconCache.object(forKey: key) {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 24, height: 24)
        appIconCache.setObject(icon, forKey: key, cost: Self.estimatedByteCost(for: icon))
        return icon
    }

    /// Pre-warms app icons asynchronously off the main thread so panel Frame 0 never waits on LaunchServices IPC.
    func prewarmAppIconsAsync(for bundleIDs: [String]) {
        let pending = Array(Set(bundleIDs)).filter { id in
            !id.isEmpty
                && appIconCache.object(forKey: id as NSString) == nil
                && !missingAppBundleIDs.contains(id)
        }
        guard !pending.isEmpty else { return }

        Task(priority: .utility) { [weak self] in
            let resolved = await Self.resolveApplicationPathsOffMain(bundleIDs: pending)
            guard let self else { return }
            for (bundleID, path) in resolved {
                let key = bundleID as NSString
                if self.appIconCache.object(forKey: key) != nil { continue }
                if let path {
                    let icon = NSWorkspace.shared.icon(forFile: path)
                    icon.size = NSSize(width: 24, height: 24)
                    self.appIconCache.setObject(icon, forKey: key, cost: Self.estimatedByteCost(for: icon))
                } else {
                    self.recordMissingAppBundleID(bundleID)
                }
            }
        }
    }

    nonisolated private static func resolveApplicationPathsOffMain(bundleIDs: [String]) async -> [(String, String?)] {
        await Task.detached(priority: .utility) {
            bundleIDs.map { id in
                (id, NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path)
            }
        }.value
    }

    // MARK: - File Icons

    func fileIcon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = fileIconCache.object(forKey: key) {
            return cached
        }
        let icon: NSImage
        if FileManager.default.fileExists(atPath: path) {
            icon = NSWorkspace.shared.icon(forFile: path)
        } else {
            let ext = URL(fileURLWithPath: path).pathExtension
            icon = ext.isEmpty
                ? NSWorkspace.shared.icon(for: .data)
                : NSWorkspace.shared.icon(for: .init(filenameExtension: ext) ?? .data)
        }
        icon.size = NSSize(width: 24, height: 24)
        fileIconCache.setObject(icon, forKey: key, cost: Self.estimatedByteCost(for: icon))
        return icon
    }

    // MARK: - Non-Blocking Blob & Image Decoding

    func cachedBlobImage(forKey key: String?, maxPixels: Int = 160) -> NSImage? {
        guard let key else { return nil }
        return imageCache.object(forKey: "blob:\(maxPixels):\(key)" as NSString)
    }

    func loadBlobImageAsync(forKey key: String?, blobs: BlobStorage, maxPixels: Int = 160) async -> NSImage? {
        guard let key else { return nil }
        let cacheKey = "blob:\(maxPixels):\(key)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }
        let fileURL = blobs.url(forKey: key)
        let cgImage: CGImage?
        if maxPixels <= 220 {
            cgImage = await BackgroundMediaDecoder.decodeBlobThumbnail(url: fileURL, maxPixels: maxPixels)
        } else {
            cgImage = await BackgroundMediaDecoder.decodeFullImage(url: fileURL, maxPixels: maxPixels)
        }
        guard let cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        imageCache.setObject(image, forKey: cacheKey, cost: Self.byteCost(for: cgImage))
        return image
    }

    /// Synchronous convenience fallback (used only inside Quick Peek where latency is non-critical or already cached).
    func blobImage(forKey key: String?, blobs: BlobStorage) -> NSImage? {
        guard let key else { return nil }
        if let cached = cachedBlobImage(forKey: key, maxPixels: 900) {
            return cached
        }
        let cacheKey = "blob:900:\(key)" as NSString
        guard let data = blobs.loadData(forKey: key),
              let image = NSImage(data: data) else {
            return nil
        }
        imageCache.setObject(image, forKey: cacheKey, cost: Self.estimatedByteCost(for: image, fallbackPixels: 512))
        return image
    }

    func cachedDataURIImage(forID id: UUID) -> NSImage? {
        imageCache.object(forKey: "datauri:\(id.uuidString)" as NSString)
    }

    func loadDataURIImageAsync(id: UUID, rawText: String, maxPixels: Int = 160) async -> NSImage? {
        let cacheKey = "datauri:\(id.uuidString)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }
        guard let cg = await BackgroundMediaDecoder.decodeDataURI(rawText, maxPixels: maxPixels) else {
            return nil
        }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        imageCache.setObject(img, forKey: cacheKey, cost: Self.byteCost(for: cg))
        return img
    }

    func cachedImageFileThumbnail(forPath path: String, maxPixels: Int = 160) -> NSImage? {
        imageCache.object(forKey: "fileimg:\(maxPixels):\(path)" as NSString)
    }

    func loadImageFileThumbnailAsync(forPath path: String, maxPixels: Int = 160) async -> NSImage? {
        let cacheKey = "fileimg:\(maxPixels):\(path)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }
        let url = URL(fileURLWithPath: path)
        guard let cg = await BackgroundMediaDecoder.decodeBlobThumbnail(url: url, maxPixels: maxPixels) else {
            return nil
        }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        imageCache.setObject(image, forKey: cacheKey, cost: Self.byteCost(for: cg))
        return image
    }

    func imageFileThumbnail(forPath path: String, maxPixels: Int = 160) -> NSImage? {
        let cacheKey = "fileimg:\(maxPixels):\(path)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
        imageCache.setObject(image, forKey: cacheKey, cost: Self.byteCost(for: cgThumb))
        return image
    }

    func clearImages() {
        imageCache.removeAllObjects()
    }
}
