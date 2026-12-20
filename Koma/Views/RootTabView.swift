import SwiftUI
import SwiftData

struct RootTabView: View {
    @Query private var servers: [OPDSServer]

    @State private var selectedTab = 0
    @State private var activeBook: ComicBook?

    var body: some View {
        TabView(selection: $selectedTab) {
            ReadingNowView(
                onOpenBook: { book in activeBook = book },
                onSelectServerTab: { selectedTab = 2 }
            )
            .tabItem {
                Label("Reading Now", systemImage: "book.open.fill")
            }
            .tag(0)

            LibraryView(onOpenBook: { book in activeBook = book })
                .tabItem {
                    Label("Library", systemImage: "books.vertical.fill")
                }
                .tag(1)

            OPDSServersView(onOpenBook: { book in activeBook = book })
                .tabItem {
                    Label("OPDS", systemImage: "server.rack")
                }
                .tag(2)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $activeBook) { book in
            ComicReaderView(book: book, credentials: credentials(for: book))
        }
    }

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }
}
