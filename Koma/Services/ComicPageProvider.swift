import Foundation
import ImageIO
import UIKit
import ZIPFoundation
import Unrar

enum PageProviderError: LocalizedError {
    case unreadableArchive
    case emptyComic
    case invalidStreamTemplate
    case pageOutOfRange

    var errorDescription: String? {
        switch self {
        case .unreadableArchive: return "Unable to open comic archive."
        case .emptyComic: return "No readable image pages were found in this comic."
        case .invalidStreamTemplate: return "This OPDS entry does not support page streaming."
        case .pageOutOfRange: return "Requested page is out of range."
        }
    }
}

protocol ComicPageProvider: AnyObject, Sendable {
    var pageCount: Int { get }
    func pageImage(at index: Int) async -> UIImage?
    func thumbnailImage(at index: Int, maxPixelSize: CGFloat) async -> UIImage?
    func prefetch(around index: Int)
}

enum ComicImageFilter {
    static let supportedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "heic", "bmp", "tif", "tiff"
    ]

    static func isImagePath(_ path: String) -> Bool {
        if path.contains("__MACOSX/") { return false }
        let fileName = (path as NSString).lastPathComponent
        if fileName.hasPrefix(".") { return false }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return supportedExtensions.contains(ext)
    }

    static func downsample(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - CBZ / ZIP Page Provider

final class CBZPageProvider: ComicPageProvider, @unchecked Sendable {
    private let fileURL: URL
    private let entryPaths: [String]
    private let cache = NSCache<NSNumber, UIImage>()
    private let thumbCache = NSCache<NSNumber, UIImage>()
    private let lock = NSLock()

    var pageCount: Int { entryPaths.count }

    init(fileURL: URL) throws {
        self.fileURL = fileURL
        let archive = try ZIPFoundation.Archive(url: fileURL, accessMode: .read)
        let paths = archive
            .filter { $0.type == .file && ComicImageFilter.isImagePath($0.path) }
            .map { $0.path }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !paths.isEmpty else { throw PageProviderError.emptyComic }
        self.entryPaths = paths
        cache.countLimit = 14
        thumbCache.countLimit = 80
    }

    func pageImage(at index: Int) async -> UIImage? {
        guard index >= 0 && index < entryPaths.count else { return nil }
        let key = NSNumber(value: index)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let path = entryPaths[index]
        return await Task.detached(priority: .userInitiated) { [fileURL, cache, lock] in
            lock.lock()
            defer { lock.unlock() }
            guard let archive = try? ZIPFoundation.Archive(url: fileURL, accessMode: .read),
                  let entry = archive[path] else { return nil }
            var data = Data()
            _ = try? archive.extract(entry) { chunk in
                data.append(chunk)
            }
            guard let image = UIImage(data: data) else { return nil }
            cache.setObject(image, forKey: key)
            return image
        }.value
    }

    func thumbnailImage(at index: Int, maxPixelSize: CGFloat = 280) async -> UIImage? {
        guard index >= 0 && index < entryPaths.count else { return nil }
        let key = NSNumber(value: index)
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }
        let path = entryPaths[index]
        return await Task.detached(priority: .utility) { [fileURL, thumbCache, lock] in
            lock.lock()
            defer { lock.unlock() }
            guard let archive = try? ZIPFoundation.Archive(url: fileURL, accessMode: .read),
                  let entry = archive[path] else { return nil }
            var data = Data()
            _ = try? archive.extract(entry) { chunk in
                data.append(chunk)
            }
            guard let thumb = ComicImageFilter.downsample(data: data, maxPixelSize: maxPixelSize) else { return nil }
            thumbCache.setObject(thumb, forKey: key)
            return thumb
        }.value
    }

    func prefetch(around index: Int) {
        let targets = [index + 1, index + 2, index - 1].filter { $0 >= 0 && $0 < pageCount }
        for idx in targets {
            if cache.object(forKey: NSNumber(value: idx)) == nil {
                Task.detached(priority: .utility) { [weak self] in
                    _ = await self?.pageImage(at: idx)
                }
            }
        }
    }
}

// MARK: - CBR / RAR Page Provider

final class CBRPageProvider: ComicPageProvider, @unchecked Sendable {
    private let archive: Unrar.Archive
    private let imageEntries: [Unrar.Entry]
    private let cache = NSCache<NSNumber, UIImage>()
    private let thumbCache = NSCache<NSNumber, UIImage>()
    private let lock = NSLock()

    var pageCount: Int { imageEntries.count }

    init(fileURL: URL) throws {
        let archive = try Unrar.Archive(fileURL: fileURL)
        let entries = try archive.entries()
            .filter { !$0.directory && ComicImageFilter.isImagePath($0.fileName) }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        guard !entries.isEmpty else { throw PageProviderError.emptyComic }
        self.archive = archive
        self.imageEntries = entries
        cache.countLimit = 14
        thumbCache.countLimit = 80
    }

    func pageImage(at index: Int) async -> UIImage? {
        guard index >= 0 && index < imageEntries.count else { return nil }
        let key = NSNumber(value: index)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let entry = imageEntries[index]
        return await Task.detached(priority: .userInitiated) { [archive, cache, lock] in
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? archive.extract(entry),
                  let image = UIImage(data: data) else { return nil }
            cache.setObject(image, forKey: key)
            return image
        }.value
    }

    func thumbnailImage(at index: Int, maxPixelSize: CGFloat = 280) async -> UIImage? {
        guard index >= 0 && index < imageEntries.count else { return nil }
        let key = NSNumber(value: index)
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }
        let entry = imageEntries[index]
        return await Task.detached(priority: .utility) { [archive, thumbCache, lock] in
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? archive.extract(entry),
                  let thumb = ComicImageFilter.downsample(data: data, maxPixelSize: maxPixelSize) else { return nil }
            thumbCache.setObject(thumb, forKey: key)
            return thumb
        }.value
    }

    func prefetch(around index: Int) {
        let targets = [index + 1, index + 2, index - 1].filter { $0 >= 0 && $0 < pageCount }
        for idx in targets {
            if cache.object(forKey: NSNumber(value: idx)) == nil {
                Task.detached(priority: .utility) { [weak self] in
                    _ = await self?.pageImage(at: idx)
                }
            }
        }
    }
}

// MARK: - Komga OPDS-PSE Instant Streaming Page Provider

final class OPDSStreamPageProvider: ComicPageProvider, @unchecked Sendable {
    private let templateURLString: String
    private let credentials: ServerCredentials?
    private let maxWidth: Int
    let pageCount: Int

    private let cache = NSCache<NSNumber, UIImage>()
    private let thumbCache = NSCache<NSNumber, UIImage>()

    init(templateURLString: String, pageCount: Int, credentials: ServerCredentials?, maxWidth: Int = 2048) throws {
        guard !templateURLString.isEmpty, pageCount > 0 else {
            throw PageProviderError.invalidStreamTemplate
        }
        self.templateURLString = templateURLString
        self.pageCount = pageCount
        self.credentials = credentials
        self.maxWidth = maxWidth
        cache.countLimit = 20
        thumbCache.countLimit = 80
    }

    private func pageURL(for index: Int, width: Int?) -> URL? {
        let isZeroBased = templateURLString.lowercased().contains("zero_based=true")
        let pageNum = isZeroBased ? index : (index + 1)
        var resolved = templateURLString
            .replacingOccurrences(of: "{pageNumber}", with: "\(pageNum)")
            .replacingOccurrences(of: "%7BpageNumber%7D", with: "\(pageNum)", options: .caseInsensitive)
        if let width {
            resolved = resolved
                .replacingOccurrences(of: "{maxWidth}", with: "\(width)")
                .replacingOccurrences(of: "%7BmaxWidth%7D", with: "\(width)", options: .caseInsensitive)
        } else {
            resolved = resolved
                .replacingOccurrences(of: "&maxWidth={maxWidth}", with: "")
                .replacingOccurrences(of: "?maxWidth={maxWidth}", with: "")
                .replacingOccurrences(of: "{maxWidth}", with: "\(maxWidth)")
                .replacingOccurrences(of: "%7BmaxWidth%7D", with: "\(maxWidth)", options: .caseInsensitive)
        }
        return URL(string: resolved)
    }

    func pageImage(at index: Int) async -> UIImage? {
        guard index >= 0 && index < pageCount else { return nil }
        let key = NSNumber(value: index)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let url = pageURL(for: index, width: maxWidth) else { return nil }
        do {
            let data = try await OPDSClient.shared.fetchImageData(url: url, credentials: credentials)
            guard let image = UIImage(data: data) else { return nil }
            cache.setObject(image, forKey: key)
            return image
        } catch {
            return nil
        }
    }

    func thumbnailImage(at index: Int, maxPixelSize: CGFloat = 280) async -> UIImage? {
        guard index >= 0 && index < pageCount else { return nil }
        let key = NSNumber(value: index)
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }
        guard let url = pageURL(for: index, width: Int(maxPixelSize)) else { return nil }
        do {
            let data = try await OPDSClient.shared.fetchImageData(url: url, credentials: credentials)
            guard let image = ComicImageFilter.downsample(data: data, maxPixelSize: maxPixelSize) else { return nil }
            thumbCache.setObject(image, forKey: key)
            return image
        } catch {
            return nil
        }
    }

    func prefetch(around index: Int) {
        let targets = [index + 1, index + 2, index + 3, index - 1].filter { $0 >= 0 && $0 < pageCount }
        for idx in targets {
            if cache.object(forKey: NSNumber(value: idx)) == nil {
                Task.detached(priority: .utility) { [weak self] in
                    _ = await self?.pageImage(at: idx)
                }
            }
        }
    }
}

// MARK: - Provider Factory

enum ComicPageProviderFactory {
    struct BookSourceSnapshot: Sendable {
        let localFileURL: URL?
        let isDownloaded: Bool
        let format: ComicFormat
        let streamTemplateURLString: String?
        let totalPages: Int
        let streamMaxWidth: Int
    }

    static func makeProvider(from snapshot: BookSourceSnapshot, credentials: ServerCredentials?) throws -> ComicPageProvider {
        if let localURL = snapshot.localFileURL, snapshot.isDownloaded {
            let ext = localURL.pathExtension.lowercased()
            if ext == "cbr" || ext == "rar" || snapshot.format == .cbr {
                if let cbr = try? CBRPageProvider(fileURL: localURL) {
                    return cbr
                }
                return try CBZPageProvider(fileURL: localURL)
            } else {
                if let cbz = try? CBZPageProvider(fileURL: localURL) {
                    return cbz
                }
                return try CBRPageProvider(fileURL: localURL)
            }
        }

        if let template = snapshot.streamTemplateURLString, snapshot.totalPages > 0 {
            return try OPDSStreamPageProvider(
                templateURLString: template,
                pageCount: snapshot.totalPages,
                credentials: credentials,
                maxWidth: snapshot.streamMaxWidth
            )
        }

        throw PageProviderError.unreadableArchive
    }
}
