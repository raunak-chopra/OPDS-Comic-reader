import SwiftUI
import SwiftData

private struct RemoteShelfItem: Identifiable {
    let id: String
    let entry: OPDSEntry
    let baseURL: URL
    let seriesTitle: String
    let serverID: UUID
    let credentials: ServerCredentials
    let isCompleted: Bool
}

struct ReadingNowView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ComicBook.lastReadAt, order: .reverse) private var recentBooks: [ComicBook]
    @Query(sort: \ComicBook.addedAt, order: .reverse) private var addedBooks: [ComicBook]
    @Query(sort: \OPDSServer.createdAt, order: .reverse) private var servers: [OPDSServer]

    let onOpenBook: (ComicBook) -> Void
    let onSelectServerTab: () -> Void
    var onSelectServer: ((UUID) -> Void)? = nil

    @State private var remoteKeepReading: [RemoteShelfItem] = []
    @State private var remoteOnDeck: [RemoteShelfItem] = []
    @State private var isLoadingRemote = false
    @State private var lastLoadedServerID: UUID? = nil

    private let downloadManager = DownloadManager.shared

    private var continueReading: [ComicBook] {
        recentBooks.filter { $0.lastReadAt != nil && !$0.isCompleted }
    }

    private var spotlightBook: ComicBook? {
        continueReading.first
    }

    private var secondaryReading: [ComicBook] {
        Array(continueReading.dropFirst().prefix(10))
    }

    private var recentlyDownloaded: [ComicBook] {
        Array(addedBooks.filter { $0.isDownloaded }.prefix(12))
    }

    private var unreadBooks: [ComicBook] {
        Array(addedBooks.filter { !$0.isCompleted && !$0.isInProgress }.prefix(12))
    }

    private var downloadedCount: Int {
        addedBooks.filter { $0.isDownloaded }.count
    }

    private var completedCount: Int {
        addedBooks.filter { $0.isCompleted }.count
    }

    private var visibleRemoteKeepReading: [RemoteShelfItem] {
        let localActiveIDs = Set(continueReading.map(\.remoteID))
        let localCompletedIDs = Set(addedBooks.filter(\.isCompleted).map(\.remoteID))
        return remoteKeepReading.filter { !localActiveIDs.contains($0.id) && !localCompletedIDs.contains($0.id) }
    }

    private var visibleRemoteOnDeck: [RemoteShelfItem] {
        let shownIDs = Set(
            continueReading.map(\.remoteID) +
            visibleRemoteKeepReading.map(\.id) +
            addedBooks.filter(\.isCompleted).map(\.remoteID)
        )
        return remoteOnDeck.filter { !shownIDs.contains($0.id) }
    }

    private var greetingText: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Late night reading"
        }
    }

    private var hasAnyContent: Bool {
        !continueReading.isEmpty ||
        !recentlyDownloaded.isEmpty ||
        !unreadBooks.isEmpty ||
        !visibleRemoteKeepReading.isEmpty ||
        !visibleRemoteOnDeck.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                headerSummary

                if downloadManager.activeCount > 0 {
                    activeDownloadsBanner
                }

                if !hasAnyContent {
                    emptyStateView
                } else {
                    if let spotlightBook {
                        spotlightHero(for: spotlightBook)
                    }

                    if !secondaryReading.isEmpty {
                        shelfSection(title: "Continue Reading", books: secondaryReading)
                    }

                    if !visibleRemoteKeepReading.isEmpty {
                        remoteShelfSection(title: "Keep Reading on Server", items: visibleRemoteKeepReading)
                    }

                    if !visibleRemoteOnDeck.isEmpty {
                        remoteShelfSection(title: "On Deck", items: visibleRemoteOnDeck)
                    }

                    if !recentlyDownloaded.isEmpty {
                        shelfSection(title: "Downloaded Offline", books: recentlyDownloaded)
                    }

                    if !unreadBooks.isEmpty {
                        shelfSection(title: "Up Next in Library", books: unreadBooks)
                    }
                }

                serversQuickSection
            }
            .padding(.vertical, 18)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Reading Now")
        .refreshable {
            await loadRemoteShelves(force: true)
        }
        .task(id: servers.first?.id) {
            await loadRemoteShelves(force: false)
        }
    }

    // MARK: - Live Komga / OPDS Shelf Fetch

    private func loadRemoteShelves(force: Bool) async {
        guard let server = servers.first, let catalogURL = server.catalogURL else {
            remoteKeepReading = []
            remoteOnDeck = []
            lastLoadedServerID = nil
            return
        }
        if !force && lastLoadedServerID == server.id && (!remoteKeepReading.isEmpty || !remoteOnDeck.isEmpty) {
            return
        }

        let creds = ServerCredentials(server: server)
        let serverID = server.id
        isLoadingRemote = true
        defer { isLoadingRemote = false }

        do {
            let root = try await OPDSClient.shared.fetchFeed(url: catalogURL, credentials: creds)
            guard !Task.isCancelled else { return }

            let keepEntry = root.entries.first { entry in
                let lower = entry.title.lowercased()
                return !entry.isBook && (lower.contains("keep reading") || lower.contains("continue reading"))
            }
            let onDeckEntry = root.entries.first { entry in
                let lower = entry.title.lowercased()
                return !entry.isBook && (lower.contains("on deck") || lower.contains("latest books"))
            }

            async let keepItems = fetchRemoteItems(for: keepEntry, relativeTo: root.baseURL, serverID: serverID, credentials: creds)
            async let deckItems = fetchRemoteItems(for: onDeckEntry, relativeTo: root.baseURL, serverID: serverID, credentials: creds)

            let (loadedKeep, loadedDeck) = await (keepItems, deckItems)
            guard !Task.isCancelled else { return }
            remoteKeepReading = loadedKeep
            remoteOnDeck = loadedDeck
            lastLoadedServerID = serverID
        } catch {
            AppLogger.opds.debug("Homepage remote shelf fetch skipped: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func fetchRemoteItems(
        for navEntry: OPDSEntry?,
        relativeTo baseURL: URL,
        serverID: UUID,
        credentials: ServerCredentials
    ) async -> [RemoteShelfItem] {
        guard let navEntry,
              let url = navEntry.navigationLink?.resolvedURL(relativeTo: baseURL) else {
            return []
        }
        do {
            let feed = try await OPDSClient.shared.fetchFeed(url: url, credentials: credentials)
            return feed.entries
                .filter { $0.isBook && $0.pageStreamLink != nil && ($0.pageCount ?? 0) > 0 }
                .prefix(12)
                .map { entry in
                    let completed: Bool
                    if let count = entry.pageCount, count > 0, let last = entry.lastReadPage, last >= count {
                        completed = true
                    } else {
                        completed = false
                    }
                    return RemoteShelfItem(
                        id: entry.id,
                        entry: entry,
                        baseURL: feed.baseURL,
                        seriesTitle: navEntry.title,
                        serverID: serverID,
                        credentials: credentials,
                        isCompleted: completed
                    )
                }
        } catch {
            return []
        }
    }

    private func openRemoteItem(_ item: RemoteShelfItem) {
        let entry = item.entry
        if let existing = addedBooks.first(where: { $0.remoteID == entry.id }) {
            if let streamURL = entry.pageStreamLink?.resolvedTemplateString(relativeTo: item.baseURL) {
                existing.streamTemplateURLString = streamURL
            }
            if let count = entry.pageCount, count > 0 {
                existing.totalPages = count
            }
            try? modelContext.save()
            onOpenBook(existing)
            return
        }

        let book = ComicBook(
            remoteID: entry.id,
            serverID: item.serverID,
            title: entry.title,
            seriesTitle: item.seriesTitle,
            author: entry.author,
            summary: entry.summary,
            format: entry.detectedFormat,
            remoteCoverURLString: entry.fullImageLink?.resolvedURL(relativeTo: item.baseURL)?.absoluteString,
            streamTemplateURLString: entry.pageStreamLink?.resolvedTemplateString(relativeTo: item.baseURL),
            downloadURLString: entry.acquisitionLink?.resolvedURL(relativeTo: item.baseURL)?.absoluteString,
            totalPages: entry.pageCount ?? 0,
            currentPage: max(0, (entry.lastReadPage ?? 1) - 1)
        )
        modelContext.insert(book)
        try? modelContext.save()
        onOpenBook(book)
    }

    // MARK: - Header & Stats Pills

    private var headerSummary: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(greetingText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                if !addedBooks.isEmpty {
                    Text("\(addedBooks.count) \(addedBooks.count == 1 ? "issue" : "issues") in your library")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if isLoadingRemote && !hasAnyContent {
                ProgressView()
                    .scaleEffect(0.8)
            }

            if !addedBooks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        statPill(value: continueReading.count, label: "Reading", icon: "book.open.fill", tint: .accentColor)
                        statPill(value: downloadedCount, label: "Offline", icon: "arrow.down.circle.fill", tint: .blue)
                        statPill(value: completedCount, label: "Done", icon: "checkmark.circle.fill", tint: .green)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
    }

    private func statPill(value: Int, label: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            Text("\(value)")
                .font(.caption.bold().monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }

    // MARK: - Active Downloads Banner

    private var activeDownloadsBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Downloading \(downloadManager.activeCount) \(downloadManager.activeCount == 1 ? "issue" : "issues")")
                    .font(.subheadline.weight(.semibold))
                if let first = downloadManager.sortedDownloads.first {
                    Text(first.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let first = downloadManager.sortedDownloads.first, first.progress > 0 {
                Text("\(Int(first.progress * 100))%")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
        .padding(.horizontal, 24)
    }

    // MARK: - Featured Spotlight Hero

    private func spotlightHero(for book: ComicBook) -> some View {
        let creds = credentials(for: book)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Jump Back In")
                .font(.title2.bold())
                .padding(.horizontal, 24)

            Button {
                onOpenBook(book)
            } label: {
                HStack(spacing: 22) {
                    ComicCoverImage(
                        localURL: book.localCoverURL,
                        remoteURL: book.remoteCoverURLString.flatMap(URL.init(string:)),
                        credentials: creds,
                        title: book.title
                    )
                    .frame(width: 148)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            if !book.seriesTitle.isEmpty {
                                Text(book.seriesTitle.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                                    .multilineTextAlignment(.leading)
                            }
                            Text(book.isDownloaded ? "OFFLINE" : "STREAM")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.white.opacity(0.16), in: Capsule())
                        }

                        Text(book.title)
                            .font(.title2.bold())
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        if !book.author.isEmpty {
                            Text(book.author)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Page \(book.currentPage + 1) of \(max(book.totalPages, 1))")
                                Spacer()
                                Text(book.progressPercentText)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                            ProgressView(value: book.progressFraction)
                                .tint(Color.accentColor)
                        }
                        .frame(maxWidth: 420)

                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                            Text("Resume Reading")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.accentColor, in: Capsule())
                    }
                    .padding(.vertical, 8)

                    Spacer(minLength: 0)
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 240, alignment: .leading)
                .background {
                    ZStack {
                        Color(uiColor: .secondarySystemGroupedBackground)
                        ComicCoverImage(
                            localURL: book.localCoverURL,
                            remoteURL: book.remoteCoverURLString.flatMap(URL.init(string:)),
                            credentials: creds,
                            title: ""
                        )
                        .scaledToFill()
                        .blur(radius: 44)
                        .opacity(0.34)
                        .clipped()
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.15),
                                Color.black.opacity(0.55)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
        }
    }

    // MARK: - Horizontal Cover Shelves

    private func shelfSection(title: String, books: [ComicBook]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.title2.bold())
                Spacer()
                Text("\(books.count)")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            }
            .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(books) { book in
                        Button {
                            onOpenBook(book)
                        } label: {
                            ComicCardView(book: book, credentials: credentials(for: book))
                                .frame(width: 156)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
    }

    private func remoteShelfSection(title: String, items: [RemoteShelfItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.title2.bold())
                Text("LIVE")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                Spacer()
                Text("\(items.count)")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            }
            .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(items) { item in
                        Button {
                            openRemoteItem(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .bottom) {
                                    ComicCoverImage(
                                        localURL: nil,
                                        remoteURL: item.entry.thumbnailLink?.resolvedURL(relativeTo: item.baseURL),
                                        credentials: item.credentials,
                                        title: item.entry.title
                                    )

                                    VStack {
                                        HStack {
                                            Text("STREAM")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 3)
                                                .background(.black.opacity(0.7), in: Capsule())
                                            Spacer()
                                            if item.isCompleted {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.callout.weight(.semibold))
                                                    .foregroundStyle(.green)
                                                    .padding(3)
                                                    .background(.black.opacity(0.75), in: Circle())
                                            }
                                        }
                                        .padding(7)
                                        Spacer()
                                    }

                                    if let count = item.entry.pageCount, count > 0,
                                       let last = item.entry.lastReadPage, last > 0, !item.isCompleted {
                                        let frac = min(1.0, max(0.0, Double(last) / Double(count)))
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(.black.opacity(0.55))
                                                Capsule().fill(Color.accentColor)
                                                    .frame(width: max(6, geo.size.width * frac))
                                            }
                                        }
                                        .frame(height: 5)
                                        .padding(.horizontal, 8)
                                        .padding(.bottom, 8)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    if let count = item.entry.pageCount, count > 0 {
                                        Text("\(count) pages")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(width: 156)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
    }

    // MARK: - Servers Strip

    private var serversQuickSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OPDS Servers")
                .font(.title2.bold())
                .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(servers) { server in
                        Button {
                            if let onSelectServer {
                                onSelectServer(server.id)
                            } else {
                                onSelectServerTab()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 42, height: 42)
                                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(server.baseURLString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 4)
                            }
                            .padding(14)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if servers.isEmpty {
                        Button {
                            onSelectServerTab()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                Text("Add Komga / OPDS Server")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            .padding(16)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 56))
                .foregroundStyle(Color.accentColor.gradient)
            Text("Welcome to Koma")
                .font(.title.bold())
            Text("Connect your Komga or OPDS server to stream comics instantly or download CBZ & CBR issues for offline reading.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                onSelectServerTab()
            } label: {
                Label(
                    servers.isEmpty ? "Connect Komga / OPDS Server" : "Browse OPDS Catalog",
                    systemImage: servers.isEmpty ? "plus.circle.fill" : "server.rack"
                )
                .font(.headline)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
        .padding(.horizontal, 24)
    }

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }
}
