import Foundation

/// Syncs reading progress back to Komga's REST API (`PATCH /api/v1/books/{bookId}/read-progress`)
/// whenever the user turns pages or finishes a comic, matching Panels+ two-way sync.
actor KomgaSyncService {
    static let shared = KomgaSyncService()

    private let session: URLSession
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
    }

    /// Extracts the Komga book ID from either an OPDS-PSE stream URL or acquisition URL.
    /// Example: `http://host:25600/opds/v1.2/books/0ABC123XYZ/pages/{pageNumber}` -> `0ABC123XYZ`
    nonisolated static func extractKomgaBookID(from book: ComicBook) -> String? {
        let candidates = [book.streamTemplateURLString, book.downloadURLString, book.remoteCoverURLString]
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
        pendingTasks[bookID]?.cancel()
        pendingTasks[bookID] = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(900))
            }
            guard !Task.isCancelled else { return }
            await sendProgress(
                komgaBookID: komgaBookID,
                serverOrigin: serverOrigin,
                pageOneBased: max(1, pageOneBased),
                completed: completed,
                credentials: credentials
            )
        }
    }

    private func sendProgress(
        komgaBookID: String,
        serverOrigin: String,
        pageOneBased: Int,
        completed: Bool,
        credentials: ServerCredentials?
    ) async {
        let trimmed = serverOrigin.hasSuffix("/") ? String(serverOrigin.dropLast()) : serverOrigin
        guard let url = URL(string: "\(trimmed)/api/v1/books/\(komgaBookID)/read-progress") else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        credentials?.applyAuth(to: &request)

        let payload: [String: Any] = [
            "page": pageOneBased,
            "completed": completed
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        // Best-effort silent sync: never interrupts reading if offline or non-Komga OPDS server.
        _ = try? await session.data(for: request)
    }
}
