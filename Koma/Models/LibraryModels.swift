import Foundation
import SwiftData

enum AuthMethod: String, Codable, CaseIterable, Identifiable {
    case none = "None"
    case basic = "Username & Password"
    case apiKey = "Komga API Key"

    var id: String { rawValue }
}

@Model
final class OPDSServer {
    @Attribute(.unique) var id: UUID
    var name: String
    var baseURLString: String
    var catalogPath: String
    var authMethodRaw: String
    var username: String
    var createdAt: Date

    var authMethod: AuthMethod {
        get { AuthMethod(rawValue: authMethodRaw) ?? .none }
        set { authMethodRaw = newValue.rawValue }
    }

    /// Full resolved OPDS catalog URL (auto-normalizes Komga root URLs).
    var catalogURL: URL? {
        Self.resolveCatalogURL(baseURLString: baseURLString, catalogPath: catalogPath)
    }

    /// Pure URL builder so SwiftUI forms can preview/validate without allocating detached SwiftData `@Model` instances.
    static func resolveCatalogURL(baseURLString: String, catalogPath: String) -> URL? {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalizedBase = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let path = catalogPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateString: String
        if path.isEmpty {
            candidateString = normalizedBase
        } else {
            let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
            if normalizedBase.lowercased().hasSuffix(normalizedPath.lowercased()) {
                candidateString = normalizedBase
            } else {
                candidateString = normalizedBase + normalizedPath
            }
        }
        guard let url = URL(string: candidateString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    init(
        id: UUID = UUID(),
        name: String,
        baseURLString: String,
        catalogPath: String = "/opds/v1.2/catalog",
        authMethod: AuthMethod = .basic,
        username: String = "",
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.baseURLString = baseURLString
        self.catalogPath = catalogPath
        self.authMethodRaw = authMethod.rawValue
        self.username = username
        self.createdAt = createdAt
    }
}

enum ComicFormat: String, Codable {
    case cbz
    case cbr
    case stream
    case unknown

    var displayBadge: String {
        switch self {
        case .cbz: return "CBZ"
        case .cbr: return "CBR"
        case .stream: return "STREAM"
        case .unknown: return "COMIC"
        }
    }
}

@Model
final class ComicBook {
    @Attribute(.unique) var id: UUID
    /// Stable remote OPDS entry identifier (to match downloads / streaming progress).
    @Attribute(.unique) var remoteID: String
    var serverID: UUID?
    var title: String
    var seriesTitle: String
    var author: String
    var summary: String
    var formatRaw: String

    /// Relative filename inside Documents/Comics/ if downloaded offline.
    var localFileName: String?
    /// Relative filename inside Documents/Covers/ for cached local cover image.
    var localCoverFileName: String?
    /// Remote cover URL for streaming or fallback.
    var remoteCoverURLString: String?
    /// Komga OPDS-PSE streaming template URL (for instant streaming without download).
    var streamTemplateURLString: String?
    /// Remote acquisition download URL.
    var downloadURLString: String?

    var fileSizeBytes: Int64
    var totalPages: Int
    var currentPage: Int
    var isCompleted: Bool
    var lastReadAt: Date?
    var addedAt: Date

    /// Per-book reading direction override (nil = use app default).
    var readingDirectionOverrideRaw: String?
    /// Position in the OPDS Read List or series feed when added/downloaded (preserves interleaved reading order offline).
    var feedOrderIndex: Int?

    static func readingOrderCompare(_ lhs: ComicBook, _ rhs: ComicBook) -> Bool {
        switch (lhs.feedOrderIndex, rhs.feedOrderIndex) {
        case let (l?, r?) where l != r:
            return l < r
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    var format: ComicFormat {
        get { ComicFormat(rawValue: formatRaw) ?? .unknown }
        set { formatRaw = newValue.rawValue }
    }

    var isDownloaded: Bool {
        guard let localFileName, !localFileName.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: Self.comicsDirectory.appendingPathComponent(localFileName).path)
    }

    var localFileURL: URL? {
        guard let localFileName, !localFileName.isEmpty else { return nil }
        return Self.comicsDirectory.appendingPathComponent(localFileName)
    }

    var localCoverURL: URL? {
        guard let localCoverFileName, !localCoverFileName.isEmpty else { return nil }
        return Self.coversDirectory.appendingPathComponent(localCoverFileName)
    }

    var progressFraction: Double {
        guard totalPages > 0 else { return 0 }
        if isCompleted { return 1.0 }
        return min(1.0, max(0.0, Double(currentPage + 1) / Double(totalPages)))
    }

    var progressPercentText: String {
        "\(Int(round(progressFraction * 100)))%"
    }

    var isInProgress: Bool {
        !isCompleted && (currentPage > 0 || lastReadAt != nil)
    }

    static var comicsDirectory: URL { LibraryStorage.comicsDirectory }
    static var coversDirectory: URL { LibraryStorage.coversDirectory }

    init(
        id: UUID = UUID(),
        remoteID: String,
        serverID: UUID? = nil,
        title: String,
        seriesTitle: String = "",
        author: String = "",
        summary: String = "",
        format: ComicFormat = .cbz,
        localFileName: String? = nil,
        localCoverFileName: String? = nil,
        remoteCoverURLString: String? = nil,
        streamTemplateURLString: String? = nil,
        downloadURLString: String? = nil,
        fileSizeBytes: Int64 = 0,
        totalPages: Int = 0,
        currentPage: Int = 0,
        isCompleted: Bool = false,
        lastReadAt: Date? = nil,
        addedAt: Date = .now,
        feedOrderIndex: Int? = nil
    ) {
        self.id = id
        self.remoteID = remoteID
        self.serverID = serverID
        self.title = title
        self.seriesTitle = seriesTitle
        self.author = author
        self.summary = summary
        self.formatRaw = format.rawValue
        self.localFileName = localFileName
        self.localCoverFileName = localCoverFileName
        self.remoteCoverURLString = remoteCoverURLString
        self.streamTemplateURLString = streamTemplateURLString
        self.downloadURLString = downloadURLString
        self.fileSizeBytes = fileSizeBytes
        self.totalPages = totalPages
        self.currentPage = currentPage
        self.isCompleted = isCompleted
        self.lastReadAt = lastReadAt
        self.addedAt = addedAt
        self.feedOrderIndex = feedOrderIndex
    }
}
