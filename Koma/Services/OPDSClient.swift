import Foundation
import CryptoKit
import UIKit

struct ServerCredentials: Sendable {
    let serverID: UUID
    let authMethod: AuthMethod
    let username: String
    let secret: String

    init(server: OPDSServer) {
        self.serverID = server.id
        self.authMethod = server.authMethod
        self.username = server.username
        self.secret = KeychainService.loadSecret(forServerID: server.id) ?? ""
    }

    init(serverID: UUID, authMethod: AuthMethod, username: String, secret: String) {
        self.serverID = serverID
        self.authMethod = authMethod
        self.username = username
        self.secret = secret
    }

    func applyAuth(to request: inout URLRequest) {
        switch authMethod {
        case .none:
            break
        case .basic:
            let raw = "\(username):\(secret)"
            if let data = raw.data(using: .utf8) {
                request.setValue("Basic \(data.base64EncodedString())", forHTTPHeaderField: "Authorization")
            }
        case .apiKey:
            if !secret.isEmpty {
                request.setValue(secret, forHTTPHeaderField: "X-API-Key")
            }
        }
    }
}

enum OPDSError: LocalizedError {
    case invalidURL
    case httpError(Int)
    case emptyResponse
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid OPDS server URL."
        case .httpError(let code): return "Server returned HTTP \(code)."
        case .emptyResponse: return "Server returned an empty response."
        case .unauthorized: return "Authentication failed. Check your username, password, or Komga API key."
        }
    }
}

actor OPDSClient {
    static let shared = OPDSClient()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: config)
    }

    func fetchFeed(url: URL, credentials: ServerCredentials?) async throws -> OPDSFeed {
        var request = URLRequest(url: url)
        request.setValue("application/atom+xml, application/xml, text/xml, */*", forHTTPHeaderField: "Accept")
        credentials?.applyAuth(to: &request)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OPDSError.emptyResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw OPDSError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw OPDSError.httpError(http.statusCode)
        }

        let parser = OPDSXMLParser(baseURL: http.url ?? url)
        return try parser.parse(data: data)
    }

    /// Resolves an OpenSearch description document to get the search URL template.
    func fetchSearchTemplate(searchDescriptionURL: URL, credentials: ServerCredentials?) async throws -> String? {
        var request = URLRequest(url: searchDescriptionURL)
        credentials?.applyAuth(to: &request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        let xml = String(data: data, encoding: .utf8) ?? ""
        // Extract template="..." from <Url type="application/atom+xml" template="..."/>
        let pattern = #"template="([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else {
            return nil
        }
        let rawTemplate = String(xml[range]).replacingOccurrences(of: "&amp;", with: "&")
        let safeTemplate = rawTemplate
            .replacingOccurrences(of: "{", with: "__KOMA_LBRACE__")
            .replacingOccurrences(of: "}", with: "__KOMA_RBRACE__")
        if let resolved = URL(string: safeTemplate, relativeTo: searchDescriptionURL)?.absoluteString {
            return resolved
                .replacingOccurrences(of: "__KOMA_LBRACE__", with: "{")
                .replacingOccurrences(of: "__KOMA_RBRACE__", with: "}")
        }
        return rawTemplate
    }

    func fetchImageData(url: URL, credentials: ServerCredentials?) async throws -> Data {
        var request = URLRequest(url: url)
        credentials?.applyAuth(to: &request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw OPDSError.emptyResponse
        }
        return data
    }
}

/// Fast authenticated cover image cache (memory + disk) for smooth 120Hz scrolling in OPDS & Library grids.
actor CoverImageCache {
    static let shared = CoverImageCache()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let cacheDirectory: URL
    private let maxDiskCacheBytes: Int64 = 250 * 1024 * 1024 // 250 MB disk cap
    private var writesSinceTrim = 0

    private init() {
        memoryCache.countLimit = 120
        memoryCache.totalCostLimit = 80 * 1024 * 1024 // 80 MB decoded bitmap cap
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        cacheDirectory = caches.appendingPathComponent("CoverCache", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        } catch {
            AppLogger.storage.error("Failed creating CoverCache: \(error.localizedDescription, privacy: .public)")
        }
    }

    func image(for url: URL, credentials: ServerCredentials?) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        let diskURL = cacheDirectory.appendingPathComponent(Self.sha256Key(url.absoluteString) + ".img")
        if let data = try? Data(contentsOf: diskURL), let img = UIImage(data: data) {
            // Touch modification date for LRU-style disk trimming
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: diskURL.path)
            memoryCache.setObject(img, forKey: key, cost: ComicImageFilter.estimatedBitmapBytes(for: img))
            return img
        }

        do {
            let data = try await OPDSClient.shared.fetchImageData(url: url, credentials: credentials)
            guard let img = UIImage(data: data) else { return nil }
            do {
                try data.write(to: diskURL, options: .atomic)
                writesSinceTrim += 1
                if writesSinceTrim >= 25 {
                    writesSinceTrim = 0
                    trimDiskCacheIfNeeded()
                }
            } catch {
                AppLogger.storage.warning("Failed writing cover cache file: \(error.localizedDescription, privacy: .public)")
            }
            memoryCache.setObject(img, forKey: key, cost: ComicImageFilter.estimatedBitmapBytes(for: img))
            return img
        } catch {
            AppLogger.opds.debug("Cover fetch failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func clearCache() {
        memoryCache.removeAllObjects()
        writesSinceTrim = 0
        do {
            if FileManager.default.fileExists(atPath: cacheDirectory.path) {
                try FileManager.default.removeItem(at: cacheDirectory)
            }
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        } catch {
            AppLogger.storage.error("Failed clearing cover cache: \(error.localizedDescription, privacy: .public)")
        }
    }

    func cacheSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func trimDiskCacheIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let modified: Date
        }

        var entries: [Entry] = []
        var total: Int64 = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? .distantPast
            entries.append(Entry(url: url, size: size, modified: modified))
            total += size
        }

        guard total > maxDiskCacheBytes else { return }
        let target = Int64(Double(maxDiskCacheBytes) * 0.8)
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            if total <= target { break }
            if (try? fm.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    private static func sha256Key(_ str: String) -> String {
        let digest = SHA256.hash(data: Data(str.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
