import Foundation
import SwiftData
import os

/// Centralized structured logging for Koma (visible in Console.app when debugging on iPad).
enum AppLogger {
    private static let subsystem = "com.koma.reader"

    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let opds = Logger(subsystem: subsystem, category: "opds")
    static let download = Logger(subsystem: subsystem, category: "download")
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let reader = Logger(subsystem: subsystem, category: "reader")
}

/// Single source of truth for Koma's app-managed directories, iCloud backup exclusion,
/// free-space checks, safe deletion, and startup orphan-file cleanup.
enum LibraryStorage {
    static let comicsDirectory: URL = makeExcludedDirectory(named: "Comics")
    static let coversDirectory: URL = makeExcludedDirectory(named: "Covers")

    private static func makeExcludedDirectory(named name: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
        var dir = base.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
        } catch {
            AppLogger.storage.error("Failed preparing directory \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        return dir
    }

    /// Returns true if the device has at least `minimumBytes` free for downloads.
    static func hasAvailableDiskSpace(minimumBytes: Int64) -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        do {
            let values = try home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            if let important = values.volumeAvailableCapacityForImportantUsage {
                return important >= minimumBytes
            }
            if let available = values.volumeAvailableCapacity {
                return Int64(available) >= minimumBytes
            }
        } catch {
            AppLogger.storage.warning("Could not query free disk space: \(error.localizedDescription, privacy: .public)")
        }
        return true
    }

    static func removeFileIfExists(at url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.removeItem(at: url)
        } catch {
            AppLogger.storage.error("Failed removing file \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    static func deleteBookFiles(localFileName: String?, localCoverFileName: String?) {
        if let localFileName, !localFileName.isEmpty {
            removeFileIfExists(at: comicsDirectory.appendingPathComponent(localFileName))
        }
        if let localCoverFileName, !localCoverFileName.isEmpty {
            removeFileIfExists(at: coversDirectory.appendingPathComponent(localCoverFileName))
        }
    }

    /// Removes downloaded comic files safely (only deleting from disk after SwiftData save succeeds).
    /// Streamable books keep their library entry & reading progress; offline-only books are removed.
    @MainActor
    static func deleteDownloads(for books: [ComicBook], in modelContext: ModelContext) {
        var filesToRemove: [URL] = []
        for book in books {
            if let fileName = book.localFileName, !fileName.isEmpty {
                filesToRemove.append(comicsDirectory.appendingPathComponent(fileName))
            }
            book.localFileName = nil
            book.fileSizeBytes = 0
            let canStream = !(book.streamTemplateURLString ?? "").isEmpty && book.totalPages > 0
            if !canStream {
                if let coverName = book.localCoverFileName, !coverName.isEmpty {
                    filesToRemove.append(coversDirectory.appendingPathComponent(coverName))
                }
                modelContext.delete(book)
            }
        }
        do {
            try modelContext.save()
            for url in filesToRemove {
                removeFileIfExists(at: url)
            }
        } catch {
            AppLogger.storage.error("Failed saving download cleanup: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sweeps `Comics/` and `Covers/` once on startup to remove any orphaned files
    /// left behind by a crash or failed SwiftData save during download.
    static func cleanupOrphanedFiles(keepingBookFiles: Set<String>, keepingCoverFiles: Set<String>) {
        sweepDirectory(comicsDirectory, keeping: keepingBookFiles, label: "Comics")
        sweepDirectory(coversDirectory, keeping: keepingCoverFiles, label: "Covers")
    }

    private static func sweepDirectory(_ directory: URL, keeping: Set<String>, label: String) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // Only delete orphans older than 2 minutes so active in-flight writes are never touched.
        let cutoff = Date().addingTimeInterval(-120)
        var removedCount = 0

        for fileURL in contents {
            let name = fileURL.lastPathComponent
            if keeping.contains(name) { continue }
            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard modDate < cutoff else { continue }
            do {
                try fm.removeItem(at: fileURL)
                removedCount += 1
            } catch {
                AppLogger.storage.error("Orphan sweep failed for \(label, privacy: .public)/\(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        if removedCount > 0 {
            AppLogger.storage.info("Orphan sweep removed \(removedCount) file(s) from \(label, privacy: .public)")
        }
    }
}
