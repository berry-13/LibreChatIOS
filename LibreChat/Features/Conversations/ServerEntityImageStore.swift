import LibreChatDomain
import SwiftUI

/// Shared memory cache for fetched entity images, keyed by absolute URL.
enum ServerEntityImageStore {
    private nonisolated(unsafe) static let cache = NSCache<NSString, UIImage>()

    static func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    static func store(_ image: UIImage, for url: URL) {
        store(image, for: url, sessionGeneration: currentSessionGeneration())
    }

    /// Callers capture the generation before their fetch and pass it back on
    /// store: a fetch completing after a session transition must not
    /// repopulate the cache for the new account.
    static func store(_ image: UIImage, for url: URL, sessionGeneration captured: Int) {
        guard captured == generation else { return }
        cache.setObject(image, forKey: url.absoluteString as NSString)
    }

    static func currentSessionGeneration() -> Int {
        generation
    }

    private nonisolated(unsafe) static var generation = 0

    /// Authenticated imagery is session-scoped: every account or profile
    /// transition clears the cache so one session can never render another
    /// session's avatars or icons.
    static func removeAllCachedImages() {
        generation &+= 1
        cache.removeAllObjects()
    }

    /// Entity images render at avatar/icon sizes; decoding a highly
    /// compressed source at full resolution can consume hundreds of
    /// megabytes, so the cached image is pixel-limited.
    static func downsampledImage(from data: Data, maxPixel: CGFloat = 512) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
