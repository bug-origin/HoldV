import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct StoredImageBlob: Equatable, Sendable {
    public let imageKey: String
    public let thumbnailKey: String?
    public let width: Int
    public let height: Int
    public let byteSize: Int64
}

/// Content-addressed disk storage for binary clipboard payloads (images, thumbnails, RTF, HTML).
/// Keeping large blobs on disk prevents SQLite bloat and keeps RAM tiny even with thousands of items.
public struct BlobStorage: Sendable {
    public let blobsDirectoryURL: URL

    public init(baseDirectoryURL: URL) throws {
        self.blobsDirectoryURL = baseDirectoryURL.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(
            at: blobsDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    public func url(forKey key: String) -> URL {
        blobsDirectoryURL.appendingPathComponent(key, isDirectory: false)
    }

    public func saveData(_ data: Data, fileExtension ext: String) throws -> (key: String, byteSize: Int64) {
        let hash = Self.sha256Hex(data)
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let key = cleanExt.isEmpty ? hash : "\(hash).\(cleanExt)"
        let destination = url(forKey: key)

        if !FileManager.default.fileExists(atPath: destination.path) {
            try data.write(to: destination, options: .atomic)
        }
        return (key, Int64(data.count))
    }

    public func saveImage(
        _ pngData: Data,
        width: Int? = nil,
        height: Int? = nil,
        maxThumbnailPixels: Int = 180
    ) throws -> StoredImageBlob {
        let (imageKey, byteSize) = try saveData(pngData, fileExtension: "png")

        var resolvedWidth = width ?? 0
        var resolvedHeight = height ?? 0
        var thumbnailKey: String?

        let hashPrefix = String(imageKey.prefix(64))
        let expectedThumbKey = "\(hashPrefix)_thumb.png"
        let expectedThumbURL = url(forKey: expectedThumbKey)
        let thumbAlreadyExists = FileManager.default.fileExists(atPath: expectedThumbURL.path)
        if thumbAlreadyExists {
            thumbnailKey = expectedThumbKey
        }

        if (!thumbAlreadyExists || resolvedWidth == 0 || resolvedHeight == 0),
           let source = CGImageSourceCreateWithData(pngData as CFData, nil) {
            if resolvedWidth == 0 || resolvedHeight == 0,
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                resolvedWidth = (props[kCGImagePropertyPixelWidth] as? Int) ?? resolvedWidth
                resolvedHeight = (props[kCGImagePropertyPixelHeight] as? Int) ?? resolvedHeight
            }

            if !thumbAlreadyExists {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxThumbnailPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]

                if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                    let thumbMutableData = NSMutableData()
                    if let dest = CGImageDestinationCreateWithData(
                        thumbMutableData,
                        UTType.png.identifier as CFString,
                        1,
                        nil
                    ) {
                        CGImageDestinationAddImage(dest, cgThumb, nil)
                        if CGImageDestinationFinalize(dest) {
                            let thumbData = thumbMutableData as Data
                            try thumbData.write(to: expectedThumbURL, options: .atomic)
                            thumbnailKey = expectedThumbKey
                        }
                    }
                }
            }
        }

        return StoredImageBlob(
            imageKey: imageKey,
            thumbnailKey: thumbnailKey,
            width: resolvedWidth,
            height: resolvedHeight,
            byteSize: byteSize
        )
    }

    public func loadData(forKey key: String) -> Data? {
        try? Data(contentsOf: url(forKey: key))
    }

    /// Removes any blob files on disk that are no longer referenced by any item in SQLite.
    @discardableResult
    public func collectGarbage(keeping activeKeys: Set<String>) -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: blobsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removed = 0
        for fileURL in files {
            let key = fileURL.lastPathComponent
            if !activeKeys.contains(key) {
                if (try? FileManager.default.removeItem(at: fileURL)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    public func totalByteSize() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: blobsDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for fileURL in files {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
