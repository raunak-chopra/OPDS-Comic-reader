import SwiftUI
import SwiftData

struct OPDSBrowserView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var localBooks: [ComicBook]

    let server: OPDSServer
    let feedURL: URL
    let title: String
    let onOpenBook: (ComicBook) -> Void

    @State private var entries: [OPDSEntry] = []
    @State private var currentBaseURL: URL
    @State private var nextPageURL: URL?
    @State private var searchTemplate: String?
    @State private var searchQuery = ""
    @State private var isShowingSearchResults = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var selectedBookEntry: OPDSEntry?
    @State private var pendingBookToOpen: ComicBook?
    @State private var showingEditServer = false
    @State private var didSaveServerEdit = false
    @State private var hideRead = false

    private let downloadManager = DownloadManager.shared
    private let settings = ReaderSettings.shared

    init(server: OPDSServer, feedURL: URL, title: String, inheritedSearchTemplate: String? = nil, onOpenBook: @escaping (ComicBook) -> Void) {
        self.server = server
        self.feedURL = feedURL
        self.title = title
        self.onOpenBook = onOpenBook
        self._currentBaseURL = State(initialValue: feedURL)
        self._searchTemplate = State(initialValue: inheritedSearchTemplate)
    }

    private var credentials: ServerCredentials {
        ServerCredentials(server: server)
    }

    private var navEntries: [OPDSEntry] {
        entries.filter { !$0.isBook }
    }

    private var bookEntries: [OPDSEntry] {
        entries.filter { $0.isBook }
    }

    private var displayedBookEntries: [OPDSEntry] {
        guard hideRead else { return bookEntries }
        return bookEntries.filter { entry in
            let localBook = localBooks.first { $0.remoteID == entry.id }
            return !isEntryCompleted(entry, localBook: localBook)
        }
    }

    private var unreadBooksCount: Int {
        bookEntries.filter { entry in
            let localBook = localBooks.first { $0.remoteID == entry.id }
            return !isEntryCompleted(entry, localBook: localBook)
        }.count
    }

    private var downloadableBooksCount: Int {
        let downloadedIDs = Set(localBooks.filter { $0.isDownloaded }.map { $0.remoteID })
        return bookEntries.filter {
            $0.acquisitionLink != nil &&
            !downloadedIDs.contains($0.id) &&
            !downloadManager.isDownloading(remoteID: $0.id)
        }.count
    }

    var body: some View {
        Group {
            if isLoading && entries.isEmpty {
                ProgressView("Loading \(title)...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, entries.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load Feed", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    HStack(spacing: 12) {
                        Button("Retry") {
                            Task { await loadFeed(url: server.catalogURL ?? feedURL, reset: true) }
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Edit Server") {
                            showingEditServer = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else if entries.isEmpty {
                ContentUnavailableView("Empty Catalog", systemImage: "tray", description: Text("No entries in this section."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if !navEntries.isEmpty {
                            navigationSection
                        }
                        if !bookEntries.isEmpty {
                            if displayedBookEntries.isEmpty && hideRead {
                                VStack(spacing: 12) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 40))
                                        .foregroundStyle(.green)
                                    Text("You're all caught up!")
                                        .font(.headline)
                                    Text("All \(bookEntries.count) issues here are marked as read.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Button("Show Read Issues") {
                                        hideRead = false
                                    }
                                    .buttonStyle(.bordered)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 40)
                            } else {
                                booksGridSection
                            }
                        }
                        if let nextPageURL {
                            HStack {
                                Spacer()
                                Button {
                                    Task { await loadFeed(url: nextPageURL, reset: false) }
                                } label: {
                                    if isLoadingMore {
                                        ProgressView()
                                    } else {
                                        Label("Load More", systemImage: "arrow.down.circle")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isLoadingMore)
                                Spacer()
                            }
                            .padding(.bottom, 24)
                        }
                    }
                    .padding(24)
                }
                .refreshable {
                    await loadFeed(url: feedURL, reset: true)
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if downloadableBooksCount > 0 {
                    Button {
                        let existingIDs = Set(localBooks.filter { $0.isDownloaded }.map { $0.remoteID })
                        downloadManager.downloadBatch(
                            entries: bookEntries,
                            existingLocalIDs: existingIDs,
                            feedBaseURL: currentBaseURL,
                            seriesTitle: title,
                            server: server,
                            modelContext: modelContext
                        )
                    } label: {
                        Label("Download All (\(downloadableBooksCount))", systemImage: "arrow.down.circle.fill")
                    }
                }

                if !bookEntries.isEmpty {
                    Menu {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                hideRead.toggle()
                            }
                        } label: {
                            Label(
                                hideRead ? "Show Read Issues" : "Hide Read Issues",
                                systemImage: hideRead ? "eye" : "eye.slash"
                            )
                        }

                        Divider()

                        if unreadBooksCount > 0 {
                            Button {
                                markAllBooks(read: true)
                            } label: {
                                Label("Mark All Read (\(unreadBooksCount))", systemImage: "checkmark.circle.fill")
                            }
                        }

                        if unreadBooksCount < bookEntries.count {
                            Button {
                                markAllBooks(read: false)
                            } label: {
                                Label("Mark All Unread", systemImage: "circle")
                            }
                        }
                    } label: {
                        Label("Feed Options", systemImage: hideRead ? "line.3.horizontal.decrease.circle.fill" : "ellipsis.circle")
                    }
                }

                Button {
                    showingEditServer = true
                } label: {
                    Label("Edit Server", systemImage: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $showingEditServer, onDismiss: {
            if didSaveServerEdit {
                didSaveServerEdit = false
                let target = (entries.isEmpty || errorMessage != nil) ? (server.catalogURL ?? feedURL) : feedURL
                Task { await loadFeed(url: target, reset: true) }
            }
        }) {
            AddEditServerSheet(existingServer: server) {
                didSaveServerEdit = true
            }
        }
        .searchable(text: $searchQuery, prompt: "Search this catalog")
        .onSubmit(of: .search) {
            Task { await performSearch() }
        }
        .onChange(of: searchQuery) { _, newValue in
            if newValue.isEmpty && isShowingSearchResults {
                isShowingSearchResults = false
                Task { await loadFeed(url: feedURL, reset: true) }
            }
        }
        .task {
            if entries.isEmpty {
                await loadFeed(url: feedURL, reset: true)
            }
        }
        .sheet(item: $selectedBookEntry, onDismiss: {
            if let book = pendingBookToOpen {
                pendingBookToOpen = nil
                onOpenBook(book)
            }
        }) { entry in
            OPDSBookDetailSheet(
                entry: entry,
                feedBaseURL: currentBaseURL,
                seriesTitle: title,
                feedOrderIndex: bookEntries.firstIndex(where: { $0.id == entry.id }),
                server: server,
                existingBook: localBooks.first { $0.remoteID == entry.id },
                onStreamNow: { book in
                    StreamQueueCoordinator.shared.setQueue(
                        entries: bookEntries,
                        feedBaseURL: currentBaseURL,
                        seriesTitle: title,
                        serverID: server.id
                    )
                    pendingBookToOpen = book
                    selectedBookEntry = nil
                },
                onOpenDownloaded: { book in
                    StreamQueueCoordinator.shared.setQueue(
                        entries: bookEntries,
                        feedBaseURL: currentBaseURL,
                        seriesTitle: title,
                        serverID: server.id
                    )
                    pendingBookToOpen = book
                    selectedBookEntry = nil
                }
            )
            .presentationDetents([.medium, .large])
        }
    }

    private var navigationSection: some View {
        let hasThumbnails = navEntries.contains { $0.thumbnailLink != nil }
        return Group {
            if hasThumbnails {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: settings.gridDensity.minItemWidth, maximum: 240), spacing: 20, alignment: .top)],
                    spacing: 22
                ) {
                    ForEach(navEntries) { entry in
                        if let link = entry.navigationLink,
                           let targetURL = link.resolvedURL(relativeTo: currentBaseURL) {
                            NavigationLink {
                                OPDSBrowserView(
                                    server: server,
                                    feedURL: targetURL,
                                    title: entry.title,
                                    inheritedSearchTemplate: searchTemplate,
                                    onOpenBook: onOpenBook
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ComicCoverImage(
                                        localURL: nil,
                                        remoteURL: entry.thumbnailLink?.resolvedURL(relativeTo: currentBaseURL),
                                        credentials: credentials,
                                        title: entry.title
                                    )
                                    Text(entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 280), spacing: 14, alignment: .top)],
                    spacing: 14
                ) {
                    ForEach(navEntries) { entry in
                        if let link = entry.navigationLink,
                           let targetURL = link.resolvedURL(relativeTo: currentBaseURL) {
                            NavigationLink {
                                OPDSBrowserView(
                                    server: server,
                                    feedURL: targetURL,
                                    title: entry.title,
                                    inheritedSearchTemplate: searchTemplate,
                                    onOpenBook: onOpenBook
                                )
                            } label: {
                                HStack(alignment: .top, spacing: 14) {
                                    Image(systemName: iconName(for: entry.title))
                                        .font(.title3)
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 40, height: 40)
                                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.title)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                        if !entry.summary.isEmpty {
                                            Text(entry.summary)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .padding(.top, 12)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var booksGridSection: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: settings.gridDensity.minItemWidth, maximum: 260), spacing: 20, alignment: .top)],
            spacing: 24
        ) {
            ForEach(displayedBookEntries) { entry in
                let localBook = localBooks.first { $0.remoteID == entry.id }
                let dlProgress = downloadManager.progress(for: entry.id)
                let isRead = isEntryCompleted(entry, localBook: localBook)

                Button {
                    selectedBookEntry = entry
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .bottom) {
                            ComicCoverImage(
                                localURL: localBook?.localCoverURL,
                                remoteURL: entry.thumbnailLink?.resolvedURL(relativeTo: currentBaseURL),
                                credentials: credentials,
                                title: entry.title
                            )

                            VStack {
                                HStack(spacing: 4) {
                                    Text(entry.detectedFormat.displayBadge)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(.black.opacity(0.7), in: Capsule())

                                    Spacer()

                                    if let localBook, localBook.isDownloaded {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.white)
                                            .padding(4)
                                            .background(.black.opacity(0.7), in: Circle())
                                    } else if let dlProgress {
                                        ProgressView(value: dlProgress)
                                            .progressViewStyle(.circular)
                                            .tint(.white)
                                            .scaleEffect(0.75)
                                            .padding(4)
                                            .background(.black.opacity(0.7), in: Circle())
                                    }

                                    if isRead {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.green)
                                            .padding(3)
                                            .background(.black.opacity(0.78), in: Circle())
                                            .accessibilityLabel("Read")
                                    }
                                }
                                .padding(7)
                                Spacer()
                            }

                            if let localBook, localBook.progressFraction > 0 && !localBook.isCompleted {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.black.opacity(0.55))
                                        Capsule().fill(Color.accentColor)
                                            .frame(width: max(6, geo.size.width * localBook.progressFraction))
                                    }
                                }
                                .frame(height: 5)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 8)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)

                            if let count = entry.pageCount {
                                Text("\(count) pages")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        toggleReadStatus(for: entry, existing: localBook, markRead: !isRead)
                    } label: {
                        Label(isRead ? "Mark as Unread" : "Mark as Read", systemImage: isRead ? "circle" : "checkmark.circle.fill")
                    }
                }
            }
        }
    }

    private func loadFeed(url: URL, reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
        } else {
            isLoadingMore = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }

        do {
            let feed = try await OPDSClient.shared.fetchFeed(url: url, credentials: credentials)
            currentBaseURL = feed.baseURL
            if reset {
                entries = feed.entries
            } else {
                let existingIDs = Set(entries.map(\.id))
                entries.append(contentsOf: feed.entries.filter { !existingIDs.contains($0.id) })
            }
            nextPageURL = feed.nextPageURL
            syncLocalFeedOrder()

            if searchTemplate == nil,
               let searchLink = feed.searchLink {
                if searchLink.href.contains("{searchTerms}") {
                    searchTemplate = searchLink.resolvedTemplateString(relativeTo: feed.baseURL)
                } else if let searchURL = searchLink.resolvedURL(relativeTo: feed.baseURL) {
                    searchTemplate = try? await OPDSClient.shared.fetchSearchTemplate(
                        searchDescriptionURL: searchURL,
                        credentials: credentials
                    )
                }
            }
        } catch {
            if reset {
                errorMessage = OPDSError.describe(error, url: url)
            }
        }
    }

    private func performSearch() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+#=;/?"))
        guard !query.isEmpty,
              let template = searchTemplate,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: template.replacingOccurrences(of: "{searchTerms}", with: encoded)) else {
            return
        }
        isShowingSearchResults = true
        await loadFeed(url: url, reset: true)
    }

    private func syncLocalFeedOrder() {
        let lower = title.lowercased()
        let isGenericShelf = isShowingSearchResults
            || lower.contains("keep reading")
            || lower.contains("on deck")
            || lower.contains("latest")
            || lower.contains("recently")
            || lower.contains("search")
        guard !isGenericShelf, !bookEntries.isEmpty else { return }

        var changed = false
        let localByRemoteID = Dictionary(
            localBooks.map { ($0.remoteID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for (idx, entry) in bookEntries.enumerated() {
            if let local = localByRemoteID[entry.id] {
                if local.feedOrderIndex != idx {
                    local.feedOrderIndex = idx
                    changed = true
                }
                if !title.isEmpty && local.seriesTitle != title {
                    local.seriesTitle = title
                    changed = true
                }
            }
        }
        if changed {
            try? modelContext.save()
        }
    }

    private func isEntryCompleted(_ entry: OPDSEntry, localBook: ComicBook?) -> Bool {
        if let localBook {
            return localBook.isCompleted
        }
        if let count = entry.pageCount, count > 0, let last = entry.lastReadPage, last >= count {
            return true
        }
        return false
    }

    private func markAllBooks(read: Bool) {
        for entry in bookEntries {
            let existing = localBooks.first { $0.remoteID == entry.id }
            toggleReadStatus(for: entry, existing: existing, markRead: read)
        }
    }

    private func toggleReadStatus(for entry: OPDSEntry, existing: ComicBook?, markRead: Bool) {
        let target: ComicBook
        if let existing {
            target = existing
        } else {
            let orderIdx = bookEntries.firstIndex(where: { $0.id == entry.id })
            let newBook = ComicBook(
                remoteID: entry.id,
                serverID: server.id,
                title: entry.title,
                seriesTitle: title,
                author: entry.author,
                summary: entry.summary,
                format: entry.detectedFormat,
                remoteCoverURLString: entry.fullImageLink?.resolvedURL(relativeTo: currentBaseURL)?.absoluteString,
                streamTemplateURLString: entry.pageStreamLink?.resolvedTemplateString(relativeTo: currentBaseURL),
                downloadURLString: entry.acquisitionLink?.resolvedURL(relativeTo: currentBaseURL)?.absoluteString,
                totalPages: entry.pageCount ?? 0,
                currentPage: max(0, (entry.lastReadPage ?? 1) - 1),
                feedOrderIndex: orderIdx
            )
            modelContext.insert(newBook)
            target = newBook
        }
        target.applyReadStatus(completed: markRead, credentials: credentials, modelContext: modelContext)
    }

    private func iconName(for title: String) -> String {
        let lower = title.lowercased()
        if lower.contains("keep reading") || lower.contains("continue") { return "book.open.fill" }
        if lower.contains("on deck") || lower.contains("latest") || lower.contains("new") { return "sparkles" }
        if lower.contains("series") { return "square.stack.3d.up.fill" }
        if lower.contains("librar") { return "books.vertical.fill" }
        if lower.contains("collection") || lower.contains("read list") { return "folder.fill" }
        if lower.contains("publisher") { return "building.2.fill" }
        return "folder.fill"
    }
}

struct OPDSBookDetailSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let entry: OPDSEntry
    let feedBaseURL: URL
    let seriesTitle: String
    let feedOrderIndex: Int?
    let server: OPDSServer
    let existingBook: ComicBook?
    let onStreamNow: (ComicBook) -> Void
    let onOpenDownloaded: (ComicBook) -> Void

    private let downloadManager = DownloadManager.shared
    @State private var readOverride: Bool? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                ZStack(alignment: .top) {
                    // Editorial blurred cover backdrop
                    ComicCoverImage(
                        localURL: existingBook?.localCoverURL,
                        remoteURL: entry.fullImageLink?.resolvedURL(relativeTo: feedBaseURL),
                        credentials: ServerCredentials(server: server),
                        title: ""
                    )
                    .scaledToFill()
                    .frame(maxWidth: .infinity, minHeight: 290, maxHeight: 290)
                    .blur(radius: 44)
                    .opacity(0.32)
                    .mask(
                        LinearGradient(
                            colors: [.black, .black.opacity(0.4), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .clipped()
                    .allowsHitTesting(false)

                    HStack(alignment: .top, spacing: 22) {
                        ComicCoverImage(
                            localURL: existingBook?.localCoverURL,
                            remoteURL: entry.fullImageLink?.resolvedURL(relativeTo: feedBaseURL),
                            credentials: ServerCredentials(server: server),
                            title: entry.title
                        )
                        .frame(width: 165)

                        VStack(alignment: .leading, spacing: 12) {
                            Text(seriesTitle.uppercased())
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.accentColor)

                            Text(entry.title)
                                .font(.title2.bold())

                            if !entry.author.isEmpty {
                                Text(entry.author)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 10) {
                                Label(entry.detectedFormat.displayBadge, systemImage: "doc.zipper")
                                if let pages = entry.pageCount ?? existingBook?.totalPages, pages > 0 {
                                    Label("\(pages) pages", systemImage: "book.pages")
                                }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                            actionButtons
                                .padding(.top, 6)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(24)
                }

                if !entry.summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Synopsis")
                            .font(.headline)
                        Text(entry.summary)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Issue Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let existingBook, existingBook.isDownloaded {
                Button {
                    onOpenDownloaded(existingBook)
                } label: {
                    Label("Read Offline", systemImage: "book.open.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            } else if entry.pageStreamLink != nil, (entry.pageCount ?? 0) > 0 {
                Button {
                    let book = upsertStreamableBook()
                    onStreamNow(book)
                } label: {
                    Label("Read Now (Stream)", systemImage: "bolt.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }

            if let active = downloadManager.activeDownloads[entry.id] {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: active.progress)
                    HStack {
                        Text(active.state == .queued ? "Queued..." : "Downloading... \(Int(active.progress * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel", role: .destructive) {
                            downloadManager.cancelDownload(remoteID: entry.id)
                        }
                        .font(.caption)
                    }
                }
            } else if !(existingBook?.isDownloaded ?? false), entry.acquisitionLink != nil {
                Button {
                    downloadManager.download(
                        entry: entry,
                        feedBaseURL: feedBaseURL,
                        seriesTitle: seriesTitle,
                        server: server,
                        modelContext: modelContext,
                        feedOrderIndex: feedOrderIndex
                    )
                } label: {
                    Label("Download for Offline", systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }

            let isCurrentlyRead: Bool = {
                if let readOverride { return readOverride }
                if let existingBook { return existingBook.isCompleted }
                if let count = entry.pageCount, count > 0, let last = entry.lastReadPage, last >= count {
                    return true
                }
                return false
            }()

            Button {
                let newState = !isCurrentlyRead
                let target = upsertStreamableBook()
                target.applyReadStatus(
                    completed: newState,
                    credentials: ServerCredentials(server: server),
                    modelContext: modelContext
                )
                readOverride = newState
            } label: {
                Label(
                    isCurrentlyRead ? "Read — Mark as Unread" : "Mark as Read",
                    systemImage: isCurrentlyRead ? "checkmark.circle.fill" : "checkmark.circle"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isCurrentlyRead ? .green : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
        }
    }

    private func upsertStreamableBook() -> ComicBook {
        if let existingBook {
            if let streamURL = entry.pageStreamLink?.resolvedTemplateString(relativeTo: feedBaseURL) {
                existingBook.streamTemplateURLString = streamURL
            }
            if let count = entry.pageCount, count > 0 {
                existingBook.totalPages = count
            }
            if let feedOrderIndex {
                existingBook.feedOrderIndex = feedOrderIndex
            }
            if !seriesTitle.isEmpty {
                existingBook.seriesTitle = seriesTitle
            }
            try? modelContext.save()
            return existingBook
        }

        let book = ComicBook(
            remoteID: entry.id,
            serverID: server.id,
            title: entry.title,
            seriesTitle: seriesTitle,
            author: entry.author,
            summary: entry.summary,
            format: entry.detectedFormat,
            remoteCoverURLString: entry.fullImageLink?.resolvedURL(relativeTo: feedBaseURL)?.absoluteString,
            streamTemplateURLString: entry.pageStreamLink?.resolvedTemplateString(relativeTo: feedBaseURL),
            downloadURLString: entry.acquisitionLink?.resolvedURL(relativeTo: feedBaseURL)?.absoluteString,
            totalPages: entry.pageCount ?? 0,
            currentPage: max(0, (entry.lastReadPage ?? 1) - 1),
            feedOrderIndex: feedOrderIndex
        )
        modelContext.insert(book)
        try? modelContext.save()
        return book
    }
}
