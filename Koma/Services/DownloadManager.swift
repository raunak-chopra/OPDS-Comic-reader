import Foundation
import SwiftData
import UIKit

struct ActiveDownload: Identifiable {
    let id: String // remoteID
    let title: String
    var progress: Double // 0.0 ... 1.0
    var bytesReceived: Int64
    var totalBytes: Int64
    var errorMessage: String?
}

@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    var activeDownloads: [String: ActiveDownload] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    private init() {}

    func isDownloading(remoteID: String) -> Bool {
        activeDownloads[remoteID] != nil
    }

    func progress(for remoteID: String) -> Double? {
        activeDownloads[remoteID]?.progress
    }

    func cancelDownload(remoteID: String) {
        tasks[remoteID]?.cancel()
        tasks[remoteID] = nil
        activeDownloads[remoteID] = nil
    }

    func download(
        entry: OPDSEntry,
        feedBaseURL: URL,
        seriesTitle: String,
        server: OPDSServer,
        modelContext: ModelContext
    ) {
        guard activeDownloads[entry.id] == nil else { return }
        guard let acqLink = entry.acquisitionLink,
              let downloadURL = acqLink.resolvedURL(relativeTo: feedBaseURL) else { return }

        let credentials = ServerCredentials(server: server)
        let format = entry.detectedFormat
        let ext = format == .cbr ? "cbr" : "cbz"
        let coverURL = entry.fullImageLink?.resolvedURL(relativeTo: feedBaseURL)
        let streamURL = entry.pageStreamLink?.resolvedURL(relativeTo: feedBaseURL)?.absoluteString
        let serverID = server.id

        activeDownloads[entry.id] = ActiveDownload(
            id: entry.id,
            title: entry.title,
            progress: 0.0,
            bytesReceived: 0,
            totalBytes: 0,
            errorMessage: nil
        )

        let task = Task {
            do {
                var request = URLRequest(url: downloadURL)
                credentials.applyAuth(to: &request)

                let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    throw OPDSError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0)
                }

                let expectedLength = http.expectedContentLength
                let safeFileName = "\(UUID().uuidString).\(ext)"
                let destinationURL = ComicBook.comicsDirectory.appendingPathComponent(safeFileName)

                FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: destinationURL)
                defer { try? handle.close() }

                var buffer = Data()
                buffer.reserveCapacity(128 * 1024)
                var received: Int64 = 0
                var lastReport = Date.distantPast

                for try await byte in asyncBytes {
                    if Task.isCancelled {
                        try? FileManager.default.removeItem(at: destinationURL)
                        return
                    }
                    buffer.append(byte)
                    received += 1
                    if buffer.count >= 64 * 1024 {
                        try handle.write(contentsOf: buffer)
                        buffer.removeAll(keepingCapacity: true)
                        if Date().timeIntervalSince(lastReport) > 0.12 {
                            lastReport = Date()
                            let frac = expectedLength > 0 ? min(0.99, Double(received) / Double(expectedLength)) : 0.25
                            activeDownloads[entry.id]?.progress = frac
                            activeDownloads[entry.id]?.bytesReceived = received
                            activeDownloads[entry.id]?.totalBytes = max(expectedLength, received)
                        }
                    }
                }
                if !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                }

                // Cache cover image locally
                var coverFileName: String?
                if let coverURL,
                   let coverData = try? await OPDSClient.shared.fetchImageData(url: coverURL, credentials: credentials) {
                    let cName = "\(UUID().uuidString).jpg"
                    let cURL = ComicBook.coversDirectory.appendingPathComponent(cName)
                    try? coverData.write(to: cURL, options: .atomic)
                    coverFileName = cName
                }

                // Detect page count from downloaded archive
                let detectedPages = Self.countPages(at: destinationURL, format: format) ?? entry.pageCount ?? 0

                // Upsert ComicBook in SwiftData
                let entryID = entry.id
                let descriptor = FetchDescriptor<ComicBook>(predicate: #Predicate { $0.remoteID == entryID })
                if let existing = try? modelContext.fetch(descriptor).first {
                    // Remove old file if replaced
                    if let oldURL = existing.localFileURL, oldURL != destinationURL {
                        try? FileManager.default.removeItem(at: oldURL)
                    }
                    existing.localFileName = safeFileName
                    if let coverFileName { existing.localCoverFileName = coverFileName }
                    existing.fileSizeBytes = received
                    if detectedPages > 0 { existing.totalPages = detectedPages }
                    existing.format = format
                } else {
                    let book = ComicBook(
                        remoteID: entry.id,
                        serverID: serverID,
                        title: entry.title,
                        seriesTitle: seriesTitle,
                        author: entry.author,
                        summary: entry.summary,
                        format: format,
                        localFileName: safeFileName,
                        localCoverFileName: coverFileName,
                        remoteCoverURLString: coverURL?.absoluteString,
                        streamTemplateURLString: streamURL,
                        downloadURLString: downloadURL.absoluteString,
                        fileSizeBytes: received,
                        totalPages: detectedPages,
                        currentPage: max(0, (entry.lastReadPage ?? 1) - 1)
                    )
                    modelContext.insert(book)
                }
                try? modelContext.save()

                activeDownloads[entry.id] = nil
                tasks[entry.id] = nil
            } catch {
                if !Task.isCancelled {
                    activeDownloads[entry.id]?.errorMessage = error.localizedDescription
                }
                tasks[entry.id] = nil
            }
        }
        tasks[entry.id] = task
    }

    private nonisolated static func countPages(at url: URL, format: ComicFormat) -> Int? {
        if format == .cbr {
            if let provider = try? CBRPageProvider(fileURL: url) {
                return provider.pageCount
            }
            return (try? CBZPageProvider(fileURL: url))?.pageCount
        } else {
            if let provider = try? CBZPageProvider(fileURL: url) {
                return provider.pageCount
            }
            return (try? CBRPageProvider(fileURL: url))?.pageCount
        }
    }
}
