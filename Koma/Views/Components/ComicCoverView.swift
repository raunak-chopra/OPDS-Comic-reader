import SwiftUI
import UIKit

/// Loads a comic cover from local disk or authenticated remote OPDS URL with smooth caching.
struct ComicCoverImage: View {
    let localURL: URL?
    let remoteURL: URL?
    let credentials: ServerCredentials?
    let title: String

    @State private var image: UIImage?
    @State private var isLoading = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity.animation(.easeIn(duration: 0.18)))
                } else {
                    placeholderView
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .aspectRatio(0.66, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
        .task(id: "\(localURL?.path ?? "")-\(remoteURL?.absoluteString ?? "")") {
            await loadCover()
        }
    }

    private var placeholderView: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.17, blue: 0.21),
                    Color(red: 0.10, green: 0.10, blue: 0.13)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 8) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.white.opacity(0.28))
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 10)
            }
        }
    }

    private func loadCover() async {
        image = nil
        if let localURL,
           let uiImg = await Task.detached(priority: .userInitiated, operation: {
               guard let data = try? Data(contentsOf: localURL) else { return nil as UIImage? }
               return UIImage(data: data)
           }).value {
            guard !Task.isCancelled else { return }
            self.image = uiImg
            return
        }
        guard let remoteURL else { return }
        if let cached = await CoverImageCache.shared.image(for: remoteURL, credentials: credentials) {
            guard !Task.isCancelled else { return }
            self.image = cached
        }
    }
}

/// Panels-style cover card for Library & Reading Now grids.
struct ComicCardView: View {
    let book: ComicBook
    let credentials: ServerCredentials?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottom) {
                ComicCoverImage(
                    localURL: book.localCoverURL,
                    remoteURL: book.remoteCoverURLString.flatMap(URL.init(string:)),
                    credentials: credentials,
                    title: book.title
                )

                // Top badges
                VStack {
                    HStack {
                        if book.isDownloaded {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        Spacer()
                        if book.isCompleted {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(3)
                                .background(.black.opacity(0.75), in: Circle())
                                .accessibilityLabel("Read")
                        }
                    }
                    .padding(7)
                    Spacer()
                }

                // Bottom progress bar (Panels style)
                if book.progressFraction > 0 && !book.isCompleted {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.black.opacity(0.55))
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: max(6, geo.size.width * book.progressFraction))
                        }
                    }
                    .frame(height: 5)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 4) {
                    if !book.seriesTitle.isEmpty {
                        Text(book.seriesTitle)
                            .lineLimit(1)
                    } else if book.totalPages > 0 {
                        Text("\(book.totalPages) pages")
                    }
                    Spacer(minLength: 4)
                    if book.isInProgress {
                        Text(book.progressPercentText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}
