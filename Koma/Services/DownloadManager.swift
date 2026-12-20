import Foundation
import SwiftData
import UIKit

enum DownloadState: Equatable {
    case queued
    case downloading(progress: Double)
    case failed(String)
}

struct ActiveDownload: Identifiable {
    let id: String // remoteID
    let title: String
    let seriesTitle: String
    var state: DownloadState
    var bytesReceived: Int64
    var totalBytes: Int64

    var progress: Double {
        if case .downloading(let p) = state { return p }
        return 0
    }

    var errorMessage: String? {
        if case .failed(let msg) = state { return msg }
        return nil
    }
}

private struct QueuedDownloadJob {
    let entry: OPDSEntry
    let feedBaseURL: URL
    let seriesTitle: String
    let server: OPDSServer
    let modelContext: ModelContext
}

@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    var activeDownloads: [String: ActiveDownload] = [:]

    private let maxConcurrent = 2
    private var queue: [QueuedDownloadJob] = []
    private var runningTasks: [String: Task<Void, Never>] = [:]

    private init() {}

    var activeCount: Int {
        activeDownloads.values.filter {
            if case .failed = $0.state { return false }
            return true
        }.count
    }

    var sortedDownloads: [ActiveDownload] {
        activeDownloads.values.sorted { lhs, rhs in
            lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    func isDownloading(remoteID: String) -> Bool {
        activeDownloads[remoteID] != nil
    }

    func progress(for remoteID: String) -> Double? {
        guard let item = activeDownloads[remoteID] else { return nil }
        switch item.state {
        case .queued: return 0.0
        case .downloading(let p): return p
        case .failed: return nil
        }
    }

    func cancelDownload(remoteID: String) {
        runningTasks[remoteID]?.cancel()
        runningTasks[remoteID] = nil
        queue.removeAll { $0.entry.id == remoteID }
        activeDownloads[remoteID] = nil
        pumpQueue()
    }

    func clearFailed() {
        for (id, item) in activeDownloads {
            if case .failed = item.state {
                activeDownloads[id] = nil
            }
        }
    }

    func cancelAll() {
        for (_, task) in runningTasks {
            task.cancel()
        }
        runningTasks.removeAll()
        queue.removeAll()
        activeDownloads.removeAll()
    }

    func download(
        entry: OPDSEntry,
        feedBaseURL: URL,
        seriesTitle: String,
        server: OPDSServer,
        modelContext: ModelContext
    ) {
        guard activeDownloads[entry.id] == nil else { return }
        guard entry.acquisitionLink?.resolvedURL(relativeTo: feedBaseURL) != nil else { return }

        activeDownloads[entry.id] = ActiveDownload(
            id: entry.id,
            title: entry.title,
            seriesTitle: seriesTitle,
            state: .queued,
            bytesReceived: 0,
            totalBytes: 0
        )

        queue.append(
            QueuedDownloadJob(
                entry: entry,
                feedBaseURL: feedBaseURL,
                seriesTitle: seriesTitle,
                server: server,
                modelContext: modelContext
            )
        )
        pumpQueue()
    }

    /// Batch-queues an entire series of OPDS entries (skipping any already downloaded).
    func downloadBatch(
        entries: [OPDSEntry],
        existingLocalIDs: Set<String>,
        feedBaseURL: URL,
        seriesTitle: String,
        server: OPDSServer,
        modelContext: ModelContext
    ) {
        for entry in entries where entry.isBook && !existingLocalIDs.contains(entry.id) {
            download(
                entry: entry,
                feedBaseURL: feedBaseURL,
                seriesTitle: seriesTitle,
                server: server,
                modelContext: modelContext
            )
        }
    }

    private func pumpQueue() {
        while runningTasks.count < maxConcurrent, !queue.isEmpty {
            let job = queue.removeFirst()
            startJob(job)
        }
    }

    private func startJob(_ job: QueuedDownloadJob) {
        let entry = job.entry
        guard let acqLink = entry.acquisitionLink,
              let downloadURL = acqLink.resolvedURL(relativeTo: job.feedBaseURL) else {
            activeDownloads[entry.id] = nil
            pumpQueue()
            return
        }

        let credentials = ServerCredentials(server: job.server)
        let format = entry.detectedFormat
        let ext = format == .cbr ? "cbr" : "cbz"
        let coverURL = entry.fullImageLink?.resolvedURL(relativeTo: job.feedBaseURL)
        let streamURL = entry.pageStreamLink?.resolvedURL(relativeTo: job.feedBaseURL)?.absoluteString
        let serverID = job.server.id

        activeDownloads[entry.id]?.state = .downloading(progress: 0.0)

        let task = Task {
            defer {
                runningTasks[entry.id] = nil
                pumpQueue()
            }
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
                            activeDownloads[entry.id]?.state = .downloading(progress: frac)
                            activeDownloads[entry.id]?.bytesReceived = received
                            activeDownloads[entry.id]?.totalBytes = max(expectedLength, received)
                        }
                    }
                }
                if !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                }

                var coverFileName: String?
                if let coverURL,
                   let coverData = try? await OPDSClient.shared.fetchImageData(url: coverURL, credentials: credentials) {
                    let cName = "\(UUID().uuidString).jpg"
                    let cURL = ComicBook.coversDirectory.appendingPathComponent(cName)
                    try? coverData.write(to: cURL, options: .atomic)
                    coverFileName = cName
                }

                let detectedPages = Self.countPages(at: destinationURL, format: format) ?? entry.pageCount ?? 0

                let entryID = entry.id
                let descriptor = FetchDescriptor<ComicBook>(predicate: #Predicate { $0.remoteID == entryID })
                if let existing = try? job.modelContext.fetch(descriptor).first {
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
                        seriesTitle: job.seriesTitle,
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
                    job.modelContext.insert(book)
                }
                try? job.modelContext.save()

                activeDownloads[entry.id] = nil
            } catch {
                if !Task.isCancelled {
                    activeDownloads[entry.id]?.state = .failed(error.localizedDescription)
                }
            }
        }
        runningTasks[entry.id] = task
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
