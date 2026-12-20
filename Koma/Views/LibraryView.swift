import SwiftUI
import SwiftData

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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                filterBar

                if filteredBooks.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "No Comics Here" : "No Matches",
                        systemImage: "books.vertical",
                        description: Text(searchText.isEmpty
                            ? "Download or stream comics from your OPDS server and they will appear in your library."
                            : "Try a different search term or filter.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: settings.gridDensity.minItemWidth, maximum: 260), spacing: 20)],
                            spacing: 24
                        ) {
                            ForEach(filteredBooks) { book in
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
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Library")
            .searchable(text: $searchText, prompt: "Search comics or series")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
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
