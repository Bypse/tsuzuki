import Foundation
import ImageIO
import LibraryKit
import Photos
import SourceKit
import UIKit
import UniformTypeIdentifiers

/// Pictures this app keeps for itself: covers made from pages, and previews of marked pages.
enum SavedPictures {
    static let covers = URL.applicationSupportDirectory.appending(path: "Covers")
    static let previews = URL.applicationSupportDirectory.appending(path: "PagePreviews")

    static func preview(_ id: String) -> URL { previews.appending(path: "\(id).jpg") }

    static func cover(_ ref: ImageRef) -> URL { covers.appending(path: ref.url.lastPathComponent) }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Deletes pictures nothing uses anymore. They're kept until the next start so that removals can be undone.
    static func clean(previews: Set<String>, covers: Set<String>) {
        for (folder, used) in [(Self.previews, previews), (Self.covers, covers)] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !used.contains(name) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }
}

/// Gets a page ready for other apps.
enum PageExport {
    enum Problem: Error, LocalizedError {
        case notAllowed
        var errorDescription: String? { "Allow Tsuzuki to add photos in the Settings app, under Apps, Tsuzuki." }
    }

    /// Writes a page to a file that other apps can open. Formats few apps know become JPEG.
    static func file(_ data: Data, named name: String) throws -> URL {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let found = CGImageSourceGetType(source) else { throw Renderer.Problem.notAnImage }
        var (data, type) = (data, UTType(found as String) ?? .jpeg)
        if ![UTType.jpeg, .png, .heic, .gif].contains(type) {
            guard let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.95) else { throw Renderer.Problem.notAnImage }
            (data, type) = (jpeg, .jpeg)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Pages")
        try? FileManager.default.removeItem(at: folder)
        let url = folder.appending(path: "\(FileImport.folderName(name)).\(type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? "jpg")")
        try SavedPictures.write(data, to: url)
        return url
    }

    /// Away from the main thread, because Photos calls back on its own.
    nonisolated static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Problem.notAllowed }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
        }
    }

    /// A cover from a page. From a long strip, only the part around `y` (0 to 1) is used.
    static func cover(_ data: Data, around y: Double) throws -> Data {
        let image = try Renderer.render(data, style: ImageStyle(maxWidth: 900))
        guard let picture = image.cgImage else { throw Renderer.Problem.notAnImage }
        let height = min(Double(picture.height), Double(picture.width) * 1.5)
        let top = min(max(0, Double(picture.height) * y - height / 2), Double(picture.height) - height)
        let area = CGRect(x: 0, y: top, width: Double(picture.width), height: height).integral
        guard let cropped = picture.cropping(to: area), let jpeg = UIImage(cgImage: cropped).jpegData(compressionQuality: 0.88) else { throw Renderer.Problem.notAnImage }
        return jpeg
    }

    static func preview(_ data: Data) throws -> Data {
        guard let jpeg = try Renderer.render(data, style: ImageStyle(maxWidth: 420)).jpegData(compressionQuality: 0.75) else { throw Renderer.Problem.notAnImage }
        return jpeg
    }
}
