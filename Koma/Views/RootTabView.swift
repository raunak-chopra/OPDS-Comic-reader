import SwiftUI
import SwiftData

/// Holds the active OPDS series feed order while streaming so "Up Next" can seamlessly jump
/// from Issue #1 -> #2 -> #3 without pre-inserting unread entries into SwiftData.
@MainActor
final class StreamQueueCoordinator {
    static let shared = StreamQueueCoordinator()

    private struct Context {
        let entries: [OPDSEntry]
        let feedBaseURL: URL
        let seriesTitle: String
        let serverID: UUID
    }

    private var context: Context?

    private init() {}

    func setQueue(entries: [OPDSEntry], feedBaseURL: URL, seriesTitle: String, serverID: UUID) {
        let sorted = entries.filter(\.isBook)
        self.context = Context(entries: sorted, feedBaseURL: feedBaseURL, seriesTitle: seriesTitle, serverID: serverID)
    }

    func clear() {
        context = nil
    }

    func nextEntry(after remoteID: String, serverID: UUID?, downloadedIDs: Set<String>) -> (entry: OPDSEntry, baseURL: URL, seriesTitle: String, serverID: UUID)? {
        guard let ctx = context, ctx.serverID == serverID,
              let idx = ctx.entries.firstIndex(where: { $0.id == remoteID }) else { return nil }
        for candidate in ctx.entries[(idx + 1)...] {
            let canStream = candidate.pageStreamLink != nil && (candidate.pageCount ?? 0) > 0
            if canStream || downloadedIDs.contains(candidate.id) {
                return (candidate, ctx.feedBaseURL, ctx.seriesTitle, ctx.serverID)
            }
        }
        return nil
    }
}

enum SidebarDestination: Hashable {
    case readingNow
    case library
    case downloads
    case allServers
    case server(UUID)
    case settings
}

struct RootTabView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \OPDSServer.createdAt, order: .reverse) private var servers: [OPDSServer]
    @Query private var allBooks: [ComicBook]

    @State private var selection: SidebarDestination? = .readingNow
    @State private var compactTab = 0
    @State private var activeBook: ComicBook?
    @State private var showingAddServer = false
    @State private var serverToEdit: OPDSServer?

    private let downloadManager = DownloadManager.shared

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                iPadSidebarLayout
            } else {
                compactTabLayout
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingAddServer) {
            AddEditServerSheet(existingServer: nil)
        }
        .sheet(item: $serverToEdit) { server in
            AddEditServerSheet(existingServer: server)
        }
        .fullScreenCover(item: $activeBook) { book in
            let nextTitle = nextIssueTitle(after: book)
            ComicReaderView(
                book: book,
                credentials: credentials(for: book),
                nextIssueTitle: nextTitle,
                onOpenNextIssue: nextTitle != nil ? {
                    openNextIssue(after: book)
                } : nil
            )
        }
    }

    // MARK: - Native iPad Panels-Style Sidebar

    private var iPadSidebarLayout: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Browse") {
                    Label("Reading Now", systemImage: "book.open.fill")
                        .tag(SidebarDestination.readingNow)

                    Label("Library", systemImage: "books.vertical.fill")
                        .badge(allBooks.count)
                        .tag(SidebarDestination.library)

                    Label("Downloads", systemImage: "arrow.down.circle.fill")
                        .badge(downloadManager.activeCount)
                        .tag(SidebarDestination.downloads)
                }

                Section {
                    ForEach(servers) { server in
                        Label(server.name, systemImage: "server.rack")
                            .tag(SidebarDestination.server(server.id))
                            .contextMenu {
                                Button {
                                    serverToEdit = server
                                } label: {
                                    Label("Edit Server", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    KeychainService.deleteSecret(forServerID: server.id)
                                    modelContext.delete(server)
                                    try? modelContext.save()
                                } label: {
                                    Label("Delete Server", systemImage: "trash")
                                }
                            }
                    }

                    Button {
                        showingAddServer = true
                    } label: {
                        Label("Add OPDS Server", systemImage: "plus.circle")
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("OPDS Servers")
                }

                Section {
                    Label("Manage Servers", systemImage: "slider.horizontal.below.rectangle")
                        .tag(SidebarDestination.allServers)
                    Label("Settings", systemImage: "gearshape.fill")
                        .tag(SidebarDestination.settings)
                }
            }
            .navigationTitle("Koma")
        } detail: {
            NavigationStack {
                detailView(for: selection ?? .readingNow)
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func detailView(for destination: SidebarDestination) -> some View {
        switch destination {
        case .readingNow:
            ReadingNowView(
                onOpenBook: { openLocalBook($0) },
                onSelectServerTab: {
                    if let first = servers.first {
                        selection = .server(first.id)
                    } else {
                        showingAddServer = true
                    }
                },
                onSelectServer: { serverID in
                    selection = .server(serverID)
                }
            )
        case .library:
            LibraryView(onOpenBook: { openLocalBook($0) })
        case .downloads:
            DownloadsView()
        case .allServers:
            OPDSServersView(onOpenBook: { activeBook = $0 })
        case .server(let id):
            if let server = servers.first(where: { $0.id == id }), let url = server.catalogURL {
                OPDSBrowserView(
                    server: server,
                    feedURL: url,
                    title: server.name,
                    onOpenBook: { activeBook = $0 }
                )
                .id(server.id)
            } else {
                OPDSServersView(onOpenBook: { activeBook = $0 })
            }
        case .settings:
            SettingsView()
        }
    }

    // MARK: - Compact / Slide-Over Tab Fallback

    private var compactTabLayout: some View {
        TabView(selection: $compactTab) {
            NavigationStack {
                ReadingNowView(
                    onOpenBook: { openLocalBook($0) },
                    onSelectServerTab: { compactTab = 2 }
                )
            }
            .tabItem { Label("Reading Now", systemImage: "book.open.fill") }
            .tag(0)

            NavigationStack {
                LibraryView(onOpenBook: { openLocalBook($0) })
            }
            .tabItem { Label("Library", systemImage: "books.vertical.fill") }
            .tag(1)

            NavigationStack {
                OPDSServersView(onOpenBook: { activeBook = $0 })
            }
            .tabItem { Label("OPDS", systemImage: "server.rack") }
            .tag(2)

            NavigationStack {
                DownloadsView()
            }
            .badge(downloadManager.activeCount)
            .tabItem { Label("Downloads", systemImage: "arrow.down.circle.fill") }
            .tag(3)

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("Settings", systemImage: "gearshape.fill") }
            .tag(4)
        }
    }

    private func openLocalBook(_ book: ComicBook) {
        StreamQueueCoordinator.shared.clear()
        activeBook = book
    }

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }

    private func nextIssueTitle(after book: ComicBook) -> String? {
        let downloadedIDs = Set(allBooks.filter(\.isDownloaded).map(\.remoteID))
        if let streamed = StreamQueueCoordinator.shared.nextEntry(
            after: book.remoteID,
            serverID: book.serverID,
            downloadedIDs: downloadedIDs
        ) {
            return streamed.entry.title
        }
        return localNextIssue(after: book)?.title
    }

    private func openNextIssue(after book: ComicBook) {
        let downloadedIDs = Set(allBooks.filter(\.isDownloaded).map(\.remoteID))
        if let streamed = StreamQueueCoordinator.shared.nextEntry(
            after: book.remoteID,
            serverID: book.serverID,
            downloadedIDs: downloadedIDs
        ) {
            let entry = streamed.entry
            if let existing = allBooks.first(where: { $0.remoteID == entry.id }) {
                if let streamURL = entry.pageStreamLink?.resolvedTemplateString(relativeTo: streamed.baseURL) {
                    existing.streamTemplateURLString = streamURL
                }
                if let count = entry.pageCount, count > 0 {
                    existing.totalPages = count
                }
                try? modelContext.save()
                activeBook = existing
                return
            }

            let nextBook = ComicBook(
                remoteID: entry.id,
                serverID: streamed.serverID,
                title: entry.title,
                seriesTitle: streamed.seriesTitle,
                author: entry.author,
                summary: entry.summary,
                format: entry.detectedFormat,
                remoteCoverURLString: entry.fullImageLink?.resolvedURL(relativeTo: streamed.baseURL)?.absoluteString,
                streamTemplateURLString: entry.pageStreamLink?.resolvedTemplateString(relativeTo: streamed.baseURL),
                downloadURLString: entry.acquisitionLink?.resolvedURL(relativeTo: streamed.baseURL)?.absoluteString,
                totalPages: entry.pageCount ?? 0,
                currentPage: max(0, (entry.lastReadPage ?? 1) - 1)
            )
            modelContext.insert(nextBook)
            try? modelContext.save()
            activeBook = nextBook
            return
        }

        if let nextLocal = localNextIssue(after: book) {
            activeBook = nextLocal
        }
    }

    /// Finds the next issue in the same local series (sorted naturally by title).
    private func localNextIssue(after book: ComicBook) -> ComicBook? {
        guard !book.seriesTitle.isEmpty else { return nil }
        let siblings = allBooks
            .filter { $0.seriesTitle == book.seriesTitle && $0.serverID == book.serverID }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard let idx = siblings.firstIndex(where: { $0.id == book.id }),
              idx + 1 < siblings.count else { return nil }
        return siblings[idx + 1]
    }
}
