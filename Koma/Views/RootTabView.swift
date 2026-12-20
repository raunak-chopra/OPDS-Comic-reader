import SwiftUI
import SwiftData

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
            ComicReaderView(
                book: book,
                credentials: credentials(for: book),
                nextIssue: nextIssue(after: book),
                onOpenNextIssue: { next in
                    activeBook = next
                }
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
                onOpenBook: { activeBook = $0 },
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
            LibraryView(onOpenBook: { activeBook = $0 })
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
                    onOpenBook: { activeBook = $0 },
                    onSelectServerTab: { compactTab = 2 }
                )
            }
            .tabItem { Label("Reading Now", systemImage: "book.open.fill") }
            .tag(0)

            NavigationStack {
                LibraryView(onOpenBook: { activeBook = $0 })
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

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }

    /// Finds the next issue in the same series (sorted naturally by title) for seamless "Up Next" transitions.
    private func nextIssue(after book: ComicBook) -> ComicBook? {
        guard !book.seriesTitle.isEmpty else { return nil }
        let siblings = allBooks
            .filter { $0.seriesTitle == book.seriesTitle && $0.serverID == book.serverID }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard let idx = siblings.firstIndex(where: { $0.id == book.id }),
              idx + 1 < siblings.count else { return nil }
        return siblings[idx + 1]
    }
}
