import SwiftUI

struct DownloadsView: View {
    private let downloadManager = DownloadManager.shared

    var body: some View {
        Group {
            if downloadManager.activeDownloads.isEmpty {
                ContentUnavailableView(
                    "No Active Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Issues you download from your Komga or OPDS servers will appear here with live progress.")
                )
            } else {
                List {
                    ForEach(downloadManager.sortedDownloads) { item in
                        HStack(spacing: 14) {
                            statusIcon(for: item.state)
                                .frame(width: 32)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                if !item.seriesTitle.isEmpty {
                                    Text(item.seriesTitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                switch item.state {
                                case .queued:
                                    Text("Queued...")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                case .downloading(let progress):
                                    ProgressView(value: progress)
                                        .tint(Color.accentColor)
                                    HStack {
                                        Text("\(Int(progress * 100))%")
                                        Spacer()
                                        if item.totalBytes > 0 {
                                            Text("\(formatBytes(item.bytesReceived)) / \(formatBytes(item.totalBytes))")
                                        }
                                    }
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                case .failed(let message):
                                    Text(message)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                        .lineLimit(2)
                                }
                            }

                            Spacer()

                            Button(role: .destructive) {
                                downloadManager.cancelDownload(remoteID: item.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            if !downloadManager.activeDownloads.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if downloadManager.activeDownloads.values.contains(where: { $0.errorMessage != nil }) {
                        Button("Clear Failed") {
                            downloadManager.clearFailed()
                        }
                    }
                    Button("Cancel All", role: .destructive) {
                        downloadManager.cancelAll()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for state: DownloadState) -> some View {
        switch state {
        case .queued:
            Image(systemName: "clock.fill")
                .foregroundStyle(.secondary)
        case .downloading:
            ProgressView()
                .tint(Color.accentColor)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
