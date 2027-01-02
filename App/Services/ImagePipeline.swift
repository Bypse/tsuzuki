import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import ImageIO
import LibraryKit
import SourceKit
import UIKit

/// How an image should be prepared for display.
struct ImageStyle: Hashable, Sendable {
    /// Largest width in pixels. Tall strips keep their full height at this width.
    var maxWidth: Int
    var cropsBorders = false
    var tone = PageTone.original
}

/// Loads, caches and prepares images away from the main thread.
actor ImagePipeline {
    private struct Key: Hashable { let image: String; let style: ImageStyle }

    private let folder: URL
    /// NSCache is safe to use from any thread.
    private nonisolated(unsafe) let memory = NSCache<NSString, UIImage>()
    private var rendering: [Key: Task<UIImage, any Error>] = [:]
    private var fetching: [String: Task<Data, any Error>] = [:]

    init(folder: URL = .cachesDirectory.appending(path: "Images")) {
        self.folder = folder
        memory.totalCostLimit = 180 * 1024 * 1024
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func cacheName(_ key: Key) -> NSString {
        "\(key.image)|\(key.style.maxWidth)|\(key.style.cropsBorders)|\(key.style.tone.rawValue)" as NSString
    }

    nonisolated func cached(_ ref: ImageRef, style: ImageStyle) -> UIImage? {
        memory.object(forKey: Self.cacheName(Key(image: ref.cacheKey, style: style)))
    }

    func image(_ ref: ImageRef, style: ImageStyle, from source: (any MangaSource)?) async throws -> UIImage {
        let key = Key(image: ref.cacheKey, style: style)
        let name = Self.cacheName(key)
        if let image = memory.object(forKey: name) { return image }
        if let task = rendering[key] { return try await task.value }
        let task = Task {
            let data = try await self.data(ref, from: source)
            return try await Task.detached(priority: .userInitiated) { try Renderer.render(data, style: style) }.value
        }
        rendering[key] = task
        defer { rendering[key] = nil }
        do {
            let image = try await task.value
            memory.setObject(image, forKey: name, cost: Int(image.size.width * image.scale * image.size.height * image.scale * 4))
            return image
        } catch let error as Renderer.Problem {
            // A damaged file would otherwise fail forever.
            try? FileManager.default.removeItem(at: file(ref))
            throw error
        }
    }

    /// The original file, from disk when possible.
    func data(_ ref: ImageRef, from source: (any MangaSource)?) async throws -> Data {
        if ref.url.isFileURL { return try Data(contentsOf: ref.url) }
        if ref.url.scheme == Manga.customCoverScheme { return try Data(contentsOf: SavedPictures.cover(ref)) }
        // Already on this device, so a second copy would only take up space.
        if ref.url.scheme == LocalSource.scheme {
            guard let source else { throw SourceError.notFound }
            return try await source.imageData(ref)
        }
        let file = file(ref)
        if let data = try? Data(contentsOf: file) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return data
        }
        guard let source else { throw SourceError.notFound }
        if let task = fetching[ref.cacheKey] { return try await task.value }
        let task = Task { try await source.imageData(ref) }
        fetching[ref.cacheKey] = task
        defer { fetching[ref.cacheKey] = nil }
        let data = try await task.value
        try? data.write(to: file, options: .atomic)
        return data
    }

    private func file(_ ref: ImageRef) -> URL {
        let hash = SHA256.hash(data: Data(ref.cacheKey.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: hash)
    }

    // MARK: Storage

    func diskUsage() -> Int { files().reduce(0) { $0 + $1.size } }

    func clear() {
        memory.removeAllObjects()
        for file in files() { try? FileManager.default.removeItem(at: file.url) }
    }

    /// Deletes the least recently used files until the cache fits.
    func trim(to limit: Int = 600 * 1024 * 1024) {
        var files = files()
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        files.sort { $0.date < $1.date }
        for file in files where total > limit * 3 / 4 {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    private func files() -> [(url: URL, size: Int, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }
}

enum Renderer {
    enum Problem: Error, LocalizedError {
        case notAnImage
        var errorDescription: String? { "This image is damaged or in a format that can't be shown." }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func render(_ data: Data, style: ImageStyle) throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw Problem.notAnImage }
        let ratio = min(1, Double(style.maxWidth) / Double(width))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int((Double(max(width, height)) * ratio).rounded(.up))),
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Problem.notAnImage }
        if style.cropsBorders, let area = contentArea(of: image), let cropped = image.cropping(to: area) { image = cropped }
        if style.tone != .original, let toned = apply(style.tone, to: image) { image = toned }
        return UIImage(cgImage: image)
    }

    private static func apply(_ tone: PageTone, to image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output: CIImage?
        switch tone {
        case .original: return image
        case .grayscale:
            let filter = CIFilter.colorControls()
            filter.inputImage = input
            filter.saturation = 0
            output = filter.outputImage
        case .sepia:
            let filter = CIFilter.sepiaTone()
            filter.inputImage = input
            filter.intensity = 0.55
            output = filter.outputImage
        case .inverted:
            let filter = CIFilter.colorInvert()
            filter.inputImage = input
            output = filter.outputImage
        }
        return output.flatMap { context.createCGImage($0, from: input.extent) }
    }

    /// Finds the picture inside a plain white or black border. Nil when there is nothing worth cropping.
    static func contentArea(of image: CGImage) -> CGRect? {
        let scale = min(1, 400 / Double(max(image.width, image.height)))
        let (width, height) = (max(1, Int(Double(image.width) * scale)), max(1, Int(Double(image.height) * scale)))
        guard width > 20, height > 20 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let corners = [pixels[0], pixels[width - 1], pixels[(height - 1) * width], pixels[height * width - 1]].map(Int.init)
        guard let low = corners.min(), let high = corners.max(), high - low < 24, high < 24 || low > 231 else { return nil }
        let border = corners.reduce(0, +) / 4
        func isPlain(_ indices: StrideTo<Int>, count: Int) -> Bool {
            var different = 0
            for index in indices where abs(Int(pixels[index]) - border) > 28 { different += 1 }
            return different <= max(1, count / 200) // Tolerates dust and compression noise.
        }
        func row(_ y: Int) -> Bool { isPlain(stride(from: y * width, to: (y + 1) * width, by: 1), count: width) }
        func column(_ x: Int) -> Bool { isPlain(stride(from: x, to: width * height, by: width), count: height) }
        var (top, bottom, left, right) = (0, height - 1, 0, width - 1)
        while top < bottom, row(top) { top += 1 }
        while bottom > top, row(bottom) { bottom -= 1 }
        while left < right, column(left) { left += 1 }
        while right > left, column(right) { right -= 1 }
        // A nearly blank page is meant to look that way.
        guard right - left > width / 3, bottom - top > height / 3 else { return nil }
        let area = CGRect(x: Double(max(0, left - 2)) / scale, y: Double(max(0, top - 2)) / scale,
                          width: Double(min(width, right + 3) - max(0, left - 2)) / scale,
                          height: Double(min(height, bottom + 3) - max(0, top - 2)) / scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let saved = 1 - (area.width * area.height) / Double(image.width * image.height)
        return saved > 0.02 ? area : nil
    }
}
