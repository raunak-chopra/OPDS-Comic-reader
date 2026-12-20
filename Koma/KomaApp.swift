import SwiftUI
import SwiftData

@main
struct KomaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .background(StartupMaintenanceView())
        }
        .modelContainer(for: [OPDSServer.self, ComicBook.self])
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                Task {
                    await KomgaSyncService.shared.flushPendingSyncs()
                }
            }
        }
    }
}

/// Runs a single lightweight orphan-file sweep on launch against live SwiftData records.
private struct StartupMaintenanceView: View {
    @Query private var books: [ComicBook]
    @State private var didSweep = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task {
                guard !didSweep else { return }
                didSweep = true
                let keptBooks = Set(books.compactMap(\.localFileName))
                let keptCovers = Set(books.compactMap(\.localCoverFileName))
                await Task.detached(priority: .utility) {
                    LibraryStorage.cleanupOrphanedFiles(
                        keepingBookFiles: keptBooks,
                        keepingCoverFiles: keptCovers
                    )
                }.value
            }
    }
}
