import SwiftUI
import SwiftData

struct ReadingNowView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ComicBook.lastReadAt, order: .reverse) private var recentBooks: [ComicBook]
    @Query(sort: \ComicBook.addedAt, order: .reverse) private var addedBooks: [ComicBook]
    @Query(sort: \OPDSServer.createdAt, order: .reverse) private var servers: [OPDSServer]

    let onOpenBook: (ComicBook) -> Void
    let onSelectServerTab: () -> Void
    var onSelectServer: ((UUID) -> Void)? = nil

    private var continueReading: [ComicBook] {
        recentBooks.filter { $0.lastReadAt != nil && !$0.isCompleted }
    }

    private var recentlyDownloaded: [ComicBook] {
        addedBooks.filter { $0.isDownloaded }.prefix(12).map { $0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if continueReading.isEmpty && recentlyDownloaded.isEmpty {
                    emptyStateView
                } else {
                    if !continueReading.isEmpty {
                        continueReadingSection
                    }
                    if !recentlyDownloaded.isEmpty {
                        recentlyAddedSection
                    }
                }

                if !servers.isEmpty {
                    serversQuickSection
                }
            }
            .padding(.vertical, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Reading Now")
    }

    private var continueReadingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Continue Reading")
                .font(.title2.bold())
                .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(continueReading) { book in
                        Button {
                            onOpenBook(book)
                        } label: {
                            heroCard(for: book)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 4)
            }
        }
    }

    private func heroCard(for book: ComicBook) -> some View {
        let creds = credentials(for: book)
        return ZStack {
            // Subtle editorial blurred cover backdrop
            ComicCoverImage(
                localURL: book.localCoverURL,
                remoteURL: book.remoteCoverURLString.flatMap(URL.init(string:)),
                credentials: creds,
                title: ""
            )
            .scaledToFill()
            .frame(width: 360, height: 220)
            .blur(radius: 36)
            .opacity(0.28)
            .clipped()
            .allowsHitTesting(false)

            HStack(spacing: 16) {
                ComicCoverImage(
                    localURL: book.localCoverURL,
                    remoteURL: book.remoteCoverURLString.flatMap(URL.init(string:)),
                    credentials: creds,
                    title: book.title
                )
                .frame(width: 132)

                VStack(alignment: .leading, spacing: 8) {
                    if !book.seriesTitle.isEmpty {
                        Text(book.seriesTitle.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }

                    Text(book.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 4)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Page \(book.currentPage + 1) of \(max(book.totalPages, 1))")
                            Spacer()
                            Text(book.progressPercentText)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        ProgressView(value: book.progressFraction)
                            .tint(Color.accentColor)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("Resume")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.accentColor, in: Capsule())
                }
                .frame(width: 185, alignment: .leading)
                .padding(.vertical, 6)
            }
            .padding(14)
        }
        .frame(width: 360, height: 220)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var recentlyAddedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Downloaded")
                .font(.title2.bold())
                .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(recentlyDownloaded) { book in
                        Button {
                            onOpenBook(book)
                        } label: {
                            ComicCardView(book: book, credentials: credentials(for: book))
                                .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
    }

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
                                    .frame(width: 40, height: 40)
                                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(server.baseURLString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(14)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
    }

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
                Label("Connect Komga / OPDS Server", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
        .padding(.horizontal, 24)
    }

    private func credentials(for book: ComicBook) -> ServerCredentials? {
        guard let sid = book.serverID, let server = servers.first(where: { $0.id == sid }) else { return nil }
        return ServerCredentials(server: server)
    }
}
