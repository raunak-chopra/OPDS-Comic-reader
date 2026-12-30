import Foundation
import SwiftData

/// Syncs reading progress back to Komga's REST API (`PATCH /api/v1/books/{bookId}/read-progress`)
/// whenever the user turns pages or finishes a comic, matching Panels+ two-way sync.
actor KomgaSyncService {
    static let shared = KomgaSyncService()

    private struct PendingPayload {
        let komgaBookID: String
        let serverOrigin: String
        let pageOneBased: Int
        let completed: Bool
        let credentials: ServerCredentials?
    }

    private let session: URLSession
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingPayloads: [UUID: PendingPayload] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
    }

    /// Extracts the Komga book ID from either an OPDS-PSE stream URL or acquisition URL.
    /// Example: `http://host:25600/opds/v1.2/books/0ABC123XYZ/pages/{pageNumber}` -> `0ABC123XYZ`
    nonisolated static func extractKomgaBookID(from book: ComicBook) -> String? {
        extractKomgaBookID(from: [book.streamTemplateURLString, book.downloadURLString, book.remoteCoverURLString])
    }

    nonisolated static func extractKomgaBookID(from candidates: [String?]) -> String? {
        let pattern = #"/books/([^/\?]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        for candidate in candidates.compactMap({ $0 }) {
            let range = NSRange(candidate.startIndex..., in: candidate)
            if let match = regex.firstMatch(in: candidate, range: range),
               let idRange = Range(match.range(at: 1), in: candidate) {
                return String(candidate[idRange])
            }
        }
        return nil
    }

    /// Extracts Komga's base URL including any reverse-proxy subpath (e.g. `https://host/komga`).
    nonisolated static func extractBaseOrigin(from urlString: String?) -> String? {
        guard let urlString else { return nil }
        let safe = urlString
            .replacingOccurrences(of: "{", with: "%7B")
            .replacingOccurrences(of: "}", with: "%7D")
        guard let url = URL(string: safe),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if let opdsRange = components.path.range(of: "/opds/", options: .caseInsensitive) {
            components.path = String(components.path[..<opdsRange.lowerBound])
        } else {
            components.path = ""
        }
        components.query = nil
        components.fragment = nil
        return components.url?.absoluteString
    }

    /// Debounced progress sync to Komga so rapid page flipping only fires one clean network call.
    func scheduleSync(
        bookID: UUID,
        komgaBookID: String,
        serverOrigin: String,
        pageOneBased: Int,
        completed: Bool,
        credentials: ServerCredentials?,
        immediate: Bool = false
    ) {
        let payload = PendingPayload(
            komgaBookID: komgaBookID,
            serverOrigin: serverOrigin,
            pageOneBased: max(1, pageOneBased),
            completed: completed,
            credentials: credentials
        )
        pendingPayloads[bookID] = payload
        pendingTasks[bookID]?.cancel()
        pendingTasks[bookID] = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(900))
            }
            guard !Task.isCancelled else { return }
            pendingPayloads[bookID] = nil
            pendingTasks[bookID] = nil
            await sendProgress(payload)
        }
    }

    /// Immediately flushes all queued debounced syncs (called when app moves to background).
    func flushPendingSyncs() async {
        let toFlush = pendingPayloads
        pendingPayloads.removeAll()
        for (_, task) in pendingTasks {
            task.cancel()
        }
        pendingTasks.removeAll()

        for (_, payload) in toFlush {
            await sendProgress(payload)
        }
    }

    /// Immediately marks a book as Read (`PATCH` completed=true) or Unread (`DELETE` read-progress) on Komga.
    func setReadStatus(
        bookID: UUID,
        komgaBookID: String,
        serverOrigin: String,
        completed: Bool,
        totalPages: Int,
        credentials: ServerCredentials?
    ) async {
        pendingTasks[bookID]?.cancel()
        pendingTasks[bookID] = nil
        pendingPayloads[bookID] = nil

        if completed {
            let payload = PendingPayload(
                komgaBookID: komgaBookID,
                serverOrigin: serverOrigin,
                pageOneBased: max(1, totalPages),
                completed: true,
                credentials: credentials
            )
            await sendProgress(payload)
        } else {
            await clearProgress(komgaBookID: komgaBookID, serverOrigin: serverOrigin, credentials: credentials)
        }
    }

    private func clearProgress(
        komgaBookID: String,
        serverOrigin: String,
        credentials: ServerCredentials?
    ) async {
        let trimmed = serverOrigin.hasSuffix("/") ? String(serverOrigin.dropLast()) : serverOrigin
        guard let encodedID = komgaBookID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(trimmed)/api/v1/books/\(encodedID)/read-progress") else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        credentials?.applyAuth(to: &request)

        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode), http.statusCode != 404 {
                AppLogger.sync.warning("Komga clear-progress returned HTTP \(http.statusCode) for book \(komgaBookID, privacy: .public)")
            }
        } catch {
            AppLogger.sync.debug("Komga clear-progress skipped/failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func sendProgress(_ item: PendingPayload) async {
        let trimmed = item.serverOrigin.hasSuffix("/") ? String(item.serverOrigin.dropLast()) : item.serverOrigin
        guard let encodedID = item.komgaBookID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(trimmed)/api/v1/books/\(encodedID)/read-progress") else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        item.credentials?.applyAuth(to: &request)

        let body: [String: Any] = [
            "page": item.pageOneBased,
            "completed": item.completed
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode), http.statusCode != 404 {
                AppLogger.sync.warning("Komga progress sync returned HTTP \(http.statusCode) for book \(item.komgaBookID, privacy: .public)")
            }
        } catch {
            AppLogger.sync.debug("Komga progress sync skipped/failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension ComicBook {
    /// Updates local read/unread state and syncs immediately to Komga when enabled.
    @MainActor
    func applyReadStatus(completed: Bool, credentials: ServerCredentials?, modelContext: ModelContext) {
        self.isCompleted = completed
        if completed {
            if self.totalPages > 0 { self.currentPage = self.totalPages - 1 }
            self.lastReadAt = .now
        } else {
            self.currentPage = 0
            self.lastReadAt = nil
        }
        do {
            try modelContext.save()
        } catch {
            AppLogger.storage.error("Failed saving read status: \(error.localizedDescription, privacy: .public)")
        }

        guard ReaderSettings.shared.komgaProgressSyncEnabled,
              let komgaBookID = KomgaSyncService.extractKomgaBookID(from: self),
              let origin = KomgaSyncService.extractBaseOrigin(from: self.streamTemplateURLString ?? self.downloadURLString) else {
            return
        }
        let bookID = self.id
        let pages = self.totalPages
        Task {
            await KomgaSyncService.shared.setReadStatus(
                bookID: bookID,
                komgaBookID: komgaBookID,
                serverOrigin: origin,
                completed: completed,
                totalPages: pages,
                credentials: credentials
            )
        }
    }
}
