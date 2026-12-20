import Foundation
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

    private init() {
        memoryCache.countLimit = 120
        memoryCache.totalCostLimit = 80 * 1024 * 1024 // 80 MB decoded bitmap cap
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDirectory = caches.appendingPathComponent("CoverCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func image(for url: URL, credentials: ServerCredentials?) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        let diskURL = cacheDirectory.appendingPathComponent(Self.hashKey(url.absoluteString) + ".img")
        if let data = try? Data(contentsOf: diskURL), let img = UIImage(data: data) {
            memoryCache.setObject(img, forKey: key, cost: ComicImageFilter.estimatedBitmapBytes(for: img))
            return img
        }

        do {
            let data = try await OPDSClient.shared.fetchImageData(url: url, credentials: credentials)
            guard let img = UIImage(data: data) else { return nil }
            try? data.write(to: diskURL, options: .atomic)
            memoryCache.setObject(img, forKey: key, cost: ComicImageFilter.estimatedBitmapBytes(for: img))
            return img
        } catch {
            return nil
        }
    }

    func clearCache() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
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

    private static func hashKey(_ str: String) -> String {
        var hash: UInt64 = 5381
        for byte in str.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return String(hash, radix: 16)
    }
}
