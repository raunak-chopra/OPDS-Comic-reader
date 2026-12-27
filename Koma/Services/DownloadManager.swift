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
    let serverID: UUID
    let credentials: ServerCredentials
    let modelContext: ModelContext
    let feedOrderIndex: Int?
}

/// Thread-safe, off-main-thread URLSessionDownloadDelegate that streams comic archives directly to disk.
private final class FileDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let destinationURL: URL
    private let lock = NSLock()

    private var continuation: CheckedContinuation<URL, Error>?
    private var activeTask: URLSessionDownloadTask?
    private var isCancelled = false
    private var hasResumed = false
    private var lastReportTime: TimeInterval = 0

    init(destinationURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    private func resumeOnce(_ result: Result<URL, Error>) {
        lock.lock()
        guard !hasResumed, let cont = continuation else {
            lock.unlock()
            return
        }
        hasResumed = true
        continuation = nil
        lock.unlock()
        cont.resume(with: result)
    }

    func start(request: URLRequest) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if isCancelled {
                    hasResumed = true
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.continuation = cont
                let task = session.downloadTask(with: request)
                self.activeTask = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            lock.lock()
            isCancelled = true
            let taskToCancel = activeTask
            lock.unlock()
            taskToCancel?.cancel()
            session.invalidateAndCancel()
            resumeOnce(.failure(CancellationError()))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        lock.lock()
        let shouldReport = (now - lastReportTime) > 0.12
        if shouldReport { lastReportTime = now }
        lock.unlock()
        if shouldReport {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                resumeOnce(.failure(OPDSError.httpError(http.statusCode)))
                return
            }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if contentType.contains("text/html") || contentType.contains("application/json") {
                resumeOnce(.failure(PageProviderError.unreadableArchive))
                return
            }
        }
        let downloadedSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        guard downloadedSize > 0 else {
            resumeOnce(.failure(OPDSError.emptyResponse))
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
            resumeOnce(.success(destinationURL))
        } catch {
            resumeOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resumeOnce(.failure(error))
        }
    }
}

@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    var activeDownloads: [String: ActiveDownload] = [:]

    private let maxConcurrent = 2
    private var queue: [QueuedDownloadJob] = []
    private var runningTasks: [String: Task<Void, Never>] = [:]
    private var runningJobIDs: [String: UUID] = [:]
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private init() {}

    private func updateBackgroundTaskState() {
        if !runningTasks.isEmpty && backgroundTaskID == .invalid {
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KomaDownloads") { [weak self] in
                Task { @MainActor in
                    self?.endBackgroundTask()
                }
            }
        } else if runningTasks.isEmpty && backgroundTaskID != .invalid {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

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
        runningJobIDs[remoteID] = nil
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
        runningJobIDs.removeAll()
        queue.removeAll()
        activeDownloads.removeAll()
    }

    func download(
        entry: OPDSEntry,
        feedBaseURL: URL,
        seriesTitle: String,
        server: OPDSServer,
        modelContext: ModelContext,
        feedOrderIndex: Int? = nil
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
                serverID: server.id,
                credentials: ServerCredentials(server: server),
                modelContext: modelContext,
                feedOrderIndex: feedOrderIndex
            )
        )
        pumpQueue()
    }

    func downloadBatch(
        entries: [OPDSEntry],
        existingLocalIDs: Set<String>,
        feedBaseURL: URL,
        seriesTitle: String,
        server: OPDSServer,
        modelContext: ModelContext
    ) {
        for (idx, entry) in entries.enumerated() where entry.isBook && !existingLocalIDs.contains(entry.id) {
            download(
                entry: entry,
                feedBaseURL: feedBaseURL,
                seriesTitle: seriesTitle,
                server: server,
                modelContext: modelContext,
                feedOrderIndex: idx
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

        let credentials = job.credentials
        let format = entry.detectedFormat
        let ext = format == .cbr ? "cbr" : "cbz"
        let coverURL = entry.fullImageLink?.resolvedURL(relativeTo: job.feedBaseURL)
        let streamURL = entry.pageStreamLink?.resolvedTemplateString(relativeTo: job.feedBaseURL)
        let serverID = job.serverID

        let jobID = UUID()
        runningJobIDs[entry.id] = jobID
        activeDownloads[entry.id]?.state = .downloading(progress: 0.0)

        let task = Task {
            defer {
                if runningJobIDs[entry.id] == jobID {
                    runningTasks[entry.id] = nil
                    runningJobIDs[entry.id] = nil
                }
                updateBackgroundTaskState()
                pumpQueue()
            }
            let safeFileName = "\(UUID().uuidString).\(ext)"
            let destinationURL = LibraryStorage.comicsDirectory.appendingPathComponent(safeFileName)
            var writtenCoverURL: URL?
            do {
                guard LibraryStorage.hasAvailableDiskSpace(minimumBytes: 150 * 1024 * 1024) else {
                    throw NSError(
                        domain: "DownloadManager",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Not enough free storage on your iPad (at least 150 MB required)."]
                    )
                }

                var request = URLRequest(url: downloadURL)
                credentials.applyAuth(to: &request)

                let entryID = entry.id
                let delegate = FileDownloadDelegate(destinationURL: destinationURL) { received, expected in
                    let frac = expected > 0 ? min(0.99, Double(received) / Double(expected)) : 0.25
                    Task { @MainActor in
                        guard DownloadManager.shared.runningJobIDs[entryID] == jobID else { return }
                        DownloadManager.shared.activeDownloads[entryID]?.state = .downloading(progress: frac)
                        DownloadManager.shared.activeDownloads[entryID]?.bytesReceived = received
                        DownloadManager.shared.activeDownloads[entryID]?.totalBytes = max(expected, received)
                    }
                }

                _ = try await delegate.start(request: request)

                let fileSize = (try? FileManager.default.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0

                // Cache cover image locally in background; only record filename if write succeeds.
                var coverFileName: String?
                if let coverURL,
                   let coverData = try? await OPDSClient.shared.fetchImageData(url: coverURL, credentials: credentials),
                   UIImage(data: coverData) != nil {
                    let cName = "\(UUID().uuidString).jpg"
                    let cURL = LibraryStorage.coversDirectory.appendingPathComponent(cName)
                    do {
                        try coverData.write(to: cURL, options: .atomic)
                        coverFileName = cName
                        writtenCoverURL = cURL
                    } catch {
                        AppLogger.download.warning("Failed saving cover for \(entry.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }

                // Count pages off the main thread
                let detectedPages = await Task.detached(priority: .utility) {
                    Self.countPages(at: destinationURL, format: format)
                }.value ?? entry.pageCount ?? 0

                guard !Task.isCancelled else {
                    throw CancellationError()
                }

                // Upsert ComicBook in SwiftData on MainActor
                let descriptor = FetchDescriptor<ComicBook>(predicate: #Predicate { $0.remoteID == entryID })
                var oldFilesToDelete: [URL] = []
                if let existing = try job.modelContext.fetch(descriptor).first {
                    if let oldURL = existing.localFileURL, oldURL != destinationURL {
                        oldFilesToDelete.append(oldURL)
                    }
                    existing.localFileName = safeFileName
                    if let coverFileName {
                        if let oldCover = existing.localCoverURL {
                            oldFilesToDelete.append(oldCover)
                        }
                        existing.localCoverFileName = coverFileName
                    }
                    existing.fileSizeBytes = fileSize
                    if detectedPages > 0 { existing.totalPages = detectedPages }
                    existing.format = format
                    if let orderIdx = job.feedOrderIndex {
                        existing.feedOrderIndex = orderIdx
                    }
                    if !job.seriesTitle.isEmpty {
                        existing.seriesTitle = job.seriesTitle
                    }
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
                        fileSizeBytes: fileSize,
                        totalPages: detectedPages,
                        currentPage: max(0, (entry.lastReadPage ?? 1) - 1),
                        feedOrderIndex: job.feedOrderIndex
                    )
                    job.modelContext.insert(book)
                }
                try job.modelContext.save()

                // Only remove superseded files after SwiftData save succeeds.
                for oldURL in oldFilesToDelete {
                    LibraryStorage.removeFileIfExists(at: oldURL)
                }

                if runningJobIDs[entry.id] == jobID {
                    activeDownloads[entry.id] = nil
                }
            } catch {
                LibraryStorage.removeFileIfExists(at: destinationURL)
                if let writtenCoverURL {
                    LibraryStorage.removeFileIfExists(at: writtenCoverURL)
                }
                if !Task.isCancelled && runningJobIDs[entry.id] == jobID {
                    AppLogger.download.error("Download failed for \(entry.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    activeDownloads[entry.id]?.state = .failed(error.localizedDescription)
                }
            }
        }
        runningTasks[entry.id] = task
        updateBackgroundTaskState()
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
