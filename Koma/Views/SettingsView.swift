import SwiftUI
import SwiftData

struct SettingsView: View {
    @Query private var books: [ComicBook]
    @State private var settings = ReaderSettings.shared
    @State private var coverCacheBytes: Int64 = 0
    @State private var showingClearAlert = false

    private var downloadedStorageBytes: Int64 {
        books.filter { $0.isDownloaded }.reduce(0) { $0 + $1.fileSizeBytes }
    }

    var body: some View {
        Form {
            Section("Default Reader Preferences") {
                Picker("Reading Direction", selection: $settings.direction) {
                    ForEach(ReadingDirection.allCases) { dir in
                        Text(dir.rawValue).tag(dir)
                    }
                }

                Picker("Page Layout", selection: $settings.layout) {
                    ForEach(ReadingLayout.allCases) { layout in
                        Text(layout.rawValue).tag(layout)
                    }
                }

                Picker("Page Fit", selection: $settings.pageFit) {
                    ForEach(PageFitMode.allCases) { fit in
                        Text(fit.rawValue).tag(fit)
                    }
                }

                Picker("Color Filter", selection: $settings.colorFilter) {
                    ForEach(ReaderColorFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }

                Picker("Canvas Background", selection: $settings.background) {
                    ForEach(ReaderBackground.allCases) { bg in
                        Text(bg.rawValue).tag(bg)
                    }
                }

                Toggle("First Page Solo in Spread Mode", isOn: $settings.coverPageSoloInDoubleMode)
                Toggle("Smart Wide-Page Splash Detection", isOn: $settings.smartWidePageDetection)
                Toggle("Always Show Subtle Page Counter", isOn: $settings.showPageNumberOverlay)
            }

            Section {
                Toggle("Two-Way Komga Progress Sync", isOn: $settings.komgaProgressSyncEnabled)
                Picker("Max Stream Resolution", selection: $settings.streamMaxWidth) {
                    Text("1600 px (Fast)").tag(1600)
                    Text("2048 px (Balanced)").tag(2048)
                    Text("2800 px (Retina Ultra)").tag(2800)
                }
            } header: {
                Text("Komga & OPDS")
            } footer: {
                Text("When enabled, turning pages in Koma automatically updates your read progress on your Komga server.")
            }

            Section("Library Appearance") {
                Toggle("Group Issues by Series", isOn: $settings.groupLibraryBySeries)
                Picker("Cover Grid Size", selection: $settings.gridDensity) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.rawValue).tag(density)
                    }
                }
            }

            Section("Storage & Cache") {
                LabeledContent("Downloaded Comics", value: formatBytes(downloadedStorageBytes))
                LabeledContent("Cover Image Cache", value: formatBytes(coverCacheBytes))
                Button("Clear Cover Cache", role: .destructive) {
                    showingClearAlert = true
                }
            }

            Section("About Koma") {
                LabeledContent("Version", value: "1.0.0")
                LabeledContent("Formats", value: "CBZ, CBR, Komga OPDS-PSE")
            }
        }
        .navigationTitle("Settings")
        .task {
            coverCacheBytes = await CoverImageCache.shared.cacheSizeBytes()
        }
        .alert("Clear Cover Cache?", isPresented: $showingClearAlert) {
            Button("Clear", role: .destructive) {
                Task {
                    await CoverImageCache.shared.clearCache()
                    coverCacheBytes = 0
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cached cover thumbnails will be re-downloaded from your OPDS server when needed.")
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
