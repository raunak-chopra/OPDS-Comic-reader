import SwiftUI
import SwiftData

private struct SeriesStack: Identifiable {
    let id: String
    let title: String
    let books: [ComicBook]

    var leadBook: ComicBook {
        books.first(where: { $0.isInProgress }) ?? books.first!
    }

    var unreadCount: Int {
        books.filter { !$0.isCompleted }.count
    }

    var averageProgress: Double {
        guard !books.isEmpty else { return 0 }
        let sum = books.reduce(0.0) { $0 + $1.progressFraction }
        return sum / Double(books.count)
    }
}

struct LibraryView: View {
    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "All"
        case downloaded = "Downloaded"
        case reading = "Reading"
        case unread = "Unread"
        case completed = "Completed"
        var id: String { rawValue }
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case recent = "Recently Read"
        case added = "Recently Added"
        case title = "Title"
        case series = "Series"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ComicBook.addedAt, order: .reverse) private var books: [ComicBook]
    @Query private var servers: [OPDSServer]

    @State private var filter: FilterMode = .all
    @State private var sort: SortMode = .added
    @State private var searchText = ""
    @State private var settings = ReaderSettings.shared

    let onOpenBook: (ComicBook) -> Void

    private var filteredBooks: [ComicBook] {
        let base = books.filter { book in
            switch filter {
            case .all: return true
            case .downloaded: return book.isDownloaded
            case .reading: return book.isInProgress
            case .unread: return !book.isInProgress && !book.isCompleted
            case .completed: return book.isCompleted
            }
        }
        let searched = searchText.trimmingCharacters(in: .whitespaces).isEmpty ? base : base.filter {
            $0.title.localizedCaseInsensitiveContains(searchText) ||
            $0.seriesTitle.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
        switch sort {
        case .recent:
            return searched.sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
        case .added:
            return searched.sorted { $0.addedAt > $1.addedAt }
        case .title:
            return searched.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .series:
            return searched.sorted {
                if $0.seriesTitle == $1.seriesTitle {
                    return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
                return $0.seriesTitle.localizedStandardCompare($1.seriesTitle) == .orderedAscending
            }
        }
    }

    private var seriesStacks: [SeriesStack] {
        let grouped = Dictionary(grouping: filteredBooks) { book in
            book.seriesTitle.isEmpty ? "Singles" : book.seriesTitle
        }
        return grouped.map { key, items in
            let sorted = items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return SeriesStack(id: key, title: key, books: sorted)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar

            if filteredBooks.isEmpty {
                ContentUnavailableView(
                    searchText.isEmpty ? "No Comics Here" : "No Matches",
                    systemImage: "books.vertical",
                    description: Text(searchText.isEmpty
                        ? "Download or stream comics from your Komga / OPDS server and they will appear in your library."
                        : "Try a different search term or filter.")
                )
            } else {
                ScrollView {
                    if settings.groupLibraryBySeries && searchText.isEmpty {
                        seriesGrid
                    } else {
                        issuesGrid(filteredBooks)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Library")
        .searchable(text: $searchText, prompt: "Search comics or series")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        settings.groupLibraryBySeries.toggle()
                    }
                } label: {
                    Label(
                        settings.groupLibraryBySeries ? "Show All Issues" : "Group by Series",
                        systemImage: settings.groupLibraryBySeries ? "square.stack.3d.up.fill" : "square.stack.3d.up"
                    )
                }

                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(SortMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }

                Menu {
                    Picker("Grid Size", selection: $settings.gridDensity) {
                        ForEach(GridDensity.allCases) { density in
                            Text(density.rawValue).tag(density)
                        }
                    }
                } label: {
                    Label("Grid", systemImage: "square.grid.2x2")
                }
            }
        }
    }

    private var seriesGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: settings.gridDensity.minItemWidth, maximum: 260), spacing: 22)],
            spacing: 26
        ) {
            ForEach(seriesStacks) { stack in
                if stack.books.count == 1, let single = stack.books.first {
                    Button {
                        onOpenBook(single)
                    } label: {
                        ComicCardView(book: single, credentials: credentials(for: single))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { bookContextMenu(for: single) }
                } else {
                    NavigationLink {
                        SeriesDetailView(
                            seriesTitle: stack.title,
                            isSinglesBucket: stack.title == "Singles" && stack.books.allSatisfy { $0.seriesTitle.isEmpty },
                            onOpenBook: onOpenBook
                        )
                    } label: {
                        seriesStackCard(stack)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(24)
    }

    private func seriesStackCard(_ stack: SeriesStack) -> some View {
        let lead = stack.leadBook
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottom) {
                // Layered Panels-style back cards
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .aspectRatio(0.66, contentMode: .fit)
                    .scaleEffect(0.92)
                    .offset(y: -10)

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.13))
                    .aspectRatio(0.66, contentMode: .fit)
                    .scaleEffect(0.96)
                    .offset(y: -5)

                ComicCoverImage(
                    localURL: lead.localCoverURL,
                    remoteURL: lead.remoteCoverURLString.flatMap(URL.init(string:)),
                    credentials: credentials(for: lead),
                    title: stack.title
                )

                // Issue count badge
                VStack {
                    HStack {
                        Spacer()
                        Text("\(stack.books.count)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.75), in: Capsule())
                    }
                    .padding(7)
                    Spacer()
                }

                if stack.averageProgress > 0 && stack.unreadCount > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.black.opacity(0.55))
                            Capsule().fill(Color.accentColor)
                                .frame(width: max(6, geo.size.width * stack.averageProgress))
                        }
                    }
                    .frame(height: 5)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
            .padding(.top, 10)

            VStack(alignment: .leading, spacing: 2) {
                Text(stack.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(stack.unreadCount == 0 ? "Completed" : "\(stack.unreadCount) unread of \(stack.books.count)")
                    .font(.caption)
                    .foregroundStyle(stack.unreadCount == 0 ? .green : .secondary)
            }
        }
    }

    private func issuesGrid(_ items: [ComicBook]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: settings.gridDensity.minItemWidth, maximum: 260), spacing: 20)],
            spacing: 24
        ) {
            ForEach(items) { book in
                Button {
                    onOpenBook(book)
                } label: {
                    ComicCardView(book: book, credentials: credentials(for: book))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    bookContextMenu(for: book)
                }
            }
        }
        .padding(24)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(FilterMode.allCases) { mode in
                    let isSelected = filter == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            filter = mode
                        }
                    } label: {
                        Text(mode.rawValue)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func bookContextMenu(for book: ComicBook) -> some View {
        Button {
            onOpenBook(book)
        } label: {
            Label("Read", systemImage: "book.open")
        }

        if book.isCompleted {
            Button {
                book.isCompleted = false
                book.currentPage = 0
                try? modelContext.save()
            } label: {
                Label("Mark as Unread", systemImage: "circle")
            }
        } else {
            Button {
                book.isCompleted = true
                if book.totalPages > 0 { book.currentPage = book.totalPages - 1 }
                try? modelContext.save()
            } label: {
                Label("Mark as Completed", systemImage: "checkmark.circle")
            }
        }

        if book.currentPage > 0 {
            Button {
                book.currentPage = 0
                book.isCompleted = false
                try? modelContext.save()
            } label: {
                Label("Reset Progress", systemImage: "arrow.counterclockwise")
            }
        }

        Divider()

        Button(role: .destructive) {
            deleteBook(book)
        } label: {
            Label(book.isDownloaded ? "Delete Download" : "Remove from Library", systemImage: "trash")
        }
    }

    private func deleteBook(_ book: ComicBook) {
        if let fileURL = book.localFileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        if let coverURL = book.localCoverURL {
            try? FileManager.default.removeItem(at: coverURL)
        }
        modelContext.delete(book)
        try? modelContext.save()
    }

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }
}

private struct SeriesDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var allBooks: [ComicBook]
    @Query private var servers: [OPDSServer]

    let seriesTitle: String
    let isSinglesBucket: Bool
    let onOpenBook: (ComicBook) -> Void

    private let settings = ReaderSettings.shared

    private var books: [ComicBook] {
        allBooks
            .filter { book in
                isSinglesBucket ? book.seriesTitle.isEmpty : book.seriesTitle == seriesTitle
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        Group {
            if books.isEmpty {
                ContentUnavailableView(
                    "No Issues Left",
                    systemImage: "books.vertical",
                    description: Text("All issues in this series have been removed.")
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: settings.gridDensity.minItemWidth, maximum: 260), spacing: 20)],
                        spacing: 24
                    ) {
                        ForEach(books) { book in
                            Button {
                                onOpenBook(book)
                            } label: {
                                ComicCardView(book: book, credentials: credentials(for: book))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { onOpenBook(book) } label: { Label("Read", systemImage: "book.open") }
                                if book.isCompleted {
                                    Button {
                                        book.isCompleted = false
                                        book.currentPage = 0
                                        try? modelContext.save()
                                    } label: { Label("Mark as Unread", systemImage: "circle") }
                                } else {
                                    Button {
                                        book.isCompleted = true
                                        if book.totalPages > 0 { book.currentPage = book.totalPages - 1 }
                                        try? modelContext.save()
                                    } label: { Label("Mark as Completed", systemImage: "checkmark.circle") }
                                }
                                if book.currentPage > 0 {
                                    Button {
                                        book.currentPage = 0
                                        book.isCompleted = false
                                        try? modelContext.save()
                                    } label: { Label("Reset Progress", systemImage: "arrow.counterclockwise") }
                                }
                                Divider()
                                Button(role: .destructive) {
                                    deleteBook(book)
                                } label: {
                                    Label(book.isDownloaded ? "Delete Download" : "Remove", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(24)
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(seriesTitle)
    }

    private func deleteBook(_ book: ComicBook) {
        if let fileURL = book.localFileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        if let coverURL = book.localCoverURL {
            try? FileManager.default.removeItem(at: coverURL)
        }
        modelContext.delete(book)
        try? modelContext.save()
    }

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }
}
