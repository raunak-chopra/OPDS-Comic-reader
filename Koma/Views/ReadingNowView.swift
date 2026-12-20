import SwiftUI
import SwiftData

struct ReadingNowView: View {
    @Query(sort: \ComicBook.lastReadAt, order: .reverse) private var recentBooks: [ComicBook]
    @Query(sort: \ComicBook.addedAt, order: .reverse) private var addedBooks: [ComicBook]
    @Query(sort: \OPDSServer.createdAt, order: .reverse) private var servers: [OPDSServer]

    let onOpenBook: (ComicBook) -> Void
    let onSelectServerTab: () -> Void
    var onSelectServer: ((UUID) -> Void)? = nil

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

    private var greetingText: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Late night reading"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                headerSummary

                if downloadManager.activeCount > 0 {
                    activeDownloadsBanner
                }

                if continueReading.isEmpty && recentlyDownloaded.isEmpty && unreadBooks.isEmpty {
                    emptyStateView
                } else {
                    if let spotlightBook {
                        spotlightHero(for: spotlightBook)
                    }

                    if !secondaryReading.isEmpty {
                        shelfSection(title: "Continue Reading", books: secondaryReading)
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
