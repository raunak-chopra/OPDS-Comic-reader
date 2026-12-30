import SwiftUI
import SwiftData
import UIKit

struct PageSpread: Identifiable, Hashable {
    let id: Int // primary page index
    let primaryIndex: Int
    let secondaryIndex: Int?
}

struct ComicReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    let book: ComicBook
    let credentials: ServerCredentials?
    let nextIssueTitle: String?
    let onOpenNextIssue: (() -> Void)?

    @State private var settings = ReaderSettings.shared
    @State private var provider: ComicPageProvider?
    @State private var loadError: String?
    @State private var currentPageIndex: Int = 0
    @State private var verticalScrollTarget: Int? = nil
    @State private var verticalReaderReady = false
    @State private var widePageIndices: Set<Int> = []
    @State private var guidedPanels: [CGRect] = []
    @State private var guidedPanelIndex: Int = 0
    @State private var guidedShowFullPage = false
    @State private var guidedPageImage: UIImage?
    @State private var guidedLoadedPageIndex: Int? = nil
    @State private var landOnLastPanelNext = false
    @State private var showHUD = true
    @State private var hudHideTask: Task<Void, Never>? = nil
    @State private var showSettingsPopover = false
    @State private var showThumbnailsSheet = false
    @State private var screenBrightness: CGFloat = UIScreen.main.brightness
    @State private var originalBrightness: CGFloat? = nil
    @State private var didAdjustBrightness = false
    @State private var skipNextSaveOnDisappear = false

    private var totalPages: Int {
        provider?.pageCount ?? max(book.totalPages, 1)
    }

    /// Respects per-series RTL/LTR preference first, then per-book override, then app default.
    private var effectiveDirection: ReadingDirection {
        if !book.seriesTitle.isEmpty,
           let seriesDir = settings.directionOverride(forSeries: book.seriesTitle, serverID: book.serverID) {
            return seriesDir
        }
        if let raw = book.readingDirectionOverrideRaw, let override = ReadingDirection(rawValue: raw) {
            return override
        }
        return settings.direction
    }

    private var isOnLastPage: Bool {
        guard let provider, provider.pageCount > 0 else { return false }
        return currentPageIndex >= provider.pageCount - 1
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let useDoubleSpread = settings.layout == .doublePage && isLandscape

            ZStack {
                settings.background.color
                    .ignoresSafeArea()

                if let loadError {
                    errorStateView(loadError)
                } else if let provider {
                    Group {
                        if settings.layout == .verticalScroll {
                            verticalReader(provider: provider)
                        } else if settings.layout == .guidedPanels {
                            guidedReader(provider: provider)
                        } else {
                            pagedReader(provider: provider, doubleSpread: useDoubleSpread)
                        }
                    }
                    .modifier(ReaderColorFilterModifier(filter: settings.colorFilter))
                } else {
                    VStack(spacing: 14) {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.2)
                        Text("Opening \(book.title)...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                // Subtle persistent page counter if enabled and HUD is hidden
                if !showHUD && settings.showPageNumberOverlay && provider != nil {
                    VStack {
                        Spacer()
                        Text("\(currentPageIndex + 1) / \(totalPages)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(.bottom, 12)
                    }
                    .allowsHitTesting(false)
                }

                // Seamless "Up Next" banner when reaching the last page of an issue
                if isOnLastPage, let nextIssueTitle, let onOpenNextIssue {
                    VStack {
                        Spacer()
                        Button {
                            saveProgress(immediateSync: true)
                            onOpenNextIssue()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("UP NEXT")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color.accentColor)
                                    Text(nextIssueTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1))
                            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, showHUD ? 120 : 32)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if showHUD {
                    hudOverlay
                        .transition(.opacity.animation(.easeInOut(duration: 0.2)))
                }
            }
        }
        .statusBarHidden(!showHUD)
        .persistentSystemOverlays(showHUD ? .automatic : .hidden)
        .task(id: book.id) {
            await openBook()
        }
        .onAppear {
            if originalBrightness == nil {
                originalBrightness = UIScreen.main.brightness
            }
        }
        .onDisappear {
            hudHideTask?.cancel()
            hudHideTask = nil
            if !skipNextSaveOnDisappear {
                saveProgress(immediateSync: true)
            }
            skipNextSaveOnDisappear = false
            if didAdjustBrightness, let originalBrightness {
                UIScreen.main.brightness = originalBrightness
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if (newPhase == .inactive || newPhase == .background) && !skipNextSaveOnDisappear {
                saveProgress(immediateSync: true)
            }
        }
        .sheet(isPresented: $showThumbnailsSheet) {
            if let provider {
                PageThumbnailsSheet(
                    provider: provider,
                    currentPage: currentPageIndex,
                    onSelectPage: { idx in
                        landOnLastPanelNext = false
                        currentPageIndex = idx
                        verticalScrollTarget = idx
                        showThumbnailsSheet = false
                        saveProgress()
                    }
                )
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) {
            if settings.layout == .guidedPanels {
                if effectiveDirection == .rightToLeft { stepGuidedBackward() } else { stepGuidedForward() }
            } else {
                if effectiveDirection == .rightToLeft { stepBackward(by: 1) } else { stepForward(by: 1) }
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            if settings.layout == .guidedPanels {
                if effectiveDirection == .rightToLeft { stepGuidedForward() } else { stepGuidedBackward() }
            } else {
                if effectiveDirection == .rightToLeft { stepForward(by: 1) } else { stepBackward(by: 1) }
            }
            return .handled
        }
        .onKeyPress(.space) {
            if settings.layout == .guidedPanels {
                stepGuidedForward()
            } else {
                stepForward(by: 1)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            saveProgress(immediateSync: true)
            dismiss()
            return .handled
        }
    }

    // MARK: - Paged Reader (Single & Landscape Double Spread)

    private func pagedReader(provider: ComicPageProvider, doubleSpread: Bool) -> some View {
        let spreads = buildSpreads(
            totalPages: provider.pageCount,
            doubleSpread: doubleSpread,
            widePages: settings.smartWidePageDetection ? widePageIndices : []
        )
        let selectedSpreadID = Binding<Int>(
            get: {
                spreadForPage(currentPageIndex, in: spreads)?.id ?? spreads.first?.id ?? 0
            },
            set: { newSpreadID in
                if let spread = spreads.first(where: { $0.id == newSpreadID }) {
                    currentPageIndex = spread.primaryIndex
                    provider.prefetch(around: spread.primaryIndex)
                    saveProgress()
                }
            }
        )

        return TabView(selection: selectedSpreadID) {
            ForEach(spreads) { spread in
                SpreadPageLoaderView(
                    provider: provider,
                    spread: spread,
                    direction: effectiveDirection,
                    pageFit: settings.pageFit,
                    showSpineShadow: settings.showSpreadSpineShadow,
                    background: settings.background,
                    onDetectWidePage: { wideIdx in
                        if !widePageIndices.contains(wideIdx) {
                            widePageIndices.insert(wideIdx)
                        }
                    },
                    onTapZone: { zone in
                        handleTapZone(zone, doubleSpread: doubleSpread)
                    }
                )
                .tag(spread.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .environment(\.layoutDirection, effectiveDirection == .rightToLeft ? .rightToLeft : .leftToRight)
        .ignoresSafeArea()
    }

    // MARK: - Panel-by-Panel Guided View Reader

    private func guidedReader(provider: ComicPageProvider) -> some View {
        let isShowingCurrentPage = (guidedLoadedPageIndex == currentPageIndex)
        let activeFocusRect: CGRect? = {
            guard isShowingCurrentPage,
                  !guidedShowFullPage,
                  guidedPanelIndex >= 0,
                  guidedPanelIndex < guidedPanels.count else { return nil }
            return guidedPanels[guidedPanelIndex]
        }()

        return ZStack {
            if isShowingCurrentPage, let img = guidedPageImage {
                ZoomableSpreadView(
                    spreadKey: "guided-\(currentPageIndex)",
                    leftImage: img,
                    rightImage: nil,
                    pageFit: .fitScreen,
                    backgroundColor: settings.background.uiColor,
                    focusRectNormalized: activeFocusRect,
                    onTapZone: { zone in
                        if zone == .center || settings.tapZonePreset == .swipeOnly {
                            toggleHUD()
                        } else if settings.tapZonePreset == .tapAnywhereNext {
                            stepGuidedForward()
                        } else if zone == .left {
                            if effectiveDirection == .rightToLeft { stepGuidedForward() } else { stepGuidedBackward() }
                        } else {
                            if effectiveDirection == .rightToLeft { stepGuidedBackward() } else { stepGuidedForward() }
                        }
                    }
                )
                .ignoresSafeArea()
            } else {
                ProgressView()
                    .tint(settings.background.isLight ? .gray : .white)
            }
        }
        .task(id: "\(currentPageIndex)-\(effectiveDirection.rawValue)") {
            await loadGuidedPage(provider: provider, index: currentPageIndex)
        }
    }

    private func loadGuidedPage(provider: ComicPageProvider, index: Int) async {
        guidedPanels = []
        guidedPanelIndex = 0
        guidedShowFullPage = false
        guidedLoadedPageIndex = nil
        let img = await provider.pageImage(at: index)
        guard !Task.isCancelled, index == currentPageIndex else { return }
        guidedPageImage = img
        guidedLoadedPageIndex = (img != nil) ? index : nil
        guard let img else { return }
        let detected = await PanelDetector.detectPanels(in: img, direction: effectiveDirection)
        guard !Task.isCancelled, index == currentPageIndex else { return }
        guidedPanels = detected
        if landOnLastPanelNext && !detected.isEmpty {
            guidedPanelIndex = detected.count - 1
        } else {
            guidedPanelIndex = 0
        }
        landOnLastPanelNext = false
        provider.prefetch(around: index)
    }

    private func stepGuidedForward() {
        if guidedShowFullPage {
            guidedShowFullPage = false
            return
        }
        if !guidedPanels.isEmpty && guidedPanelIndex + 1 < guidedPanels.count {
            guidedPanelIndex += 1
        } else {
            landOnLastPanelNext = false
            stepForward(by: 1)
        }
    }

    private func stepGuidedBackward() {
        if guidedShowFullPage {
            guidedShowFullPage = false
            return
        }
        if !guidedPanels.isEmpty && guidedPanelIndex > 0 {
            guidedPanelIndex -= 1
        } else if currentPageIndex > 0 {
            landOnLastPanelNext = true
            stepBackward(by: 1)
        }
    }

    // MARK: - Vertical Webtoon Reader

    private func verticalReader(provider: ComicPageProvider) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(0..<provider.pageCount, id: \.self) { index in
                        VerticalPageCell(provider: provider, index: index)
                            .id(index)
                            .onAppear {
                                // Ignore initial layout pass at index 0 before scrolling to the saved page.
                                guard verticalReaderReady else { return }
                                currentPageIndex = index
                                provider.prefetch(around: index)
                                saveProgress()
                            }
                    }
                }
            }
            .ignoresSafeArea()
            .onTapGesture {
                toggleHUD()
            }
            .onAppear {
                verticalReaderReady = false
                let target = currentPageIndex
                DispatchQueue.main.async {
                    proxy.scrollTo(target, anchor: .top)
                    DispatchQueue.main.async {
                        verticalReaderReady = true
                    }
                }
            }
            .onDisappear {
                verticalReaderReady = false
            }
            .onChange(of: verticalScrollTarget) { _, target in
                if let target {
                    proxy.scrollTo(target, anchor: .top)
                    verticalScrollTarget = nil
                }
            }
        }
    }

    // MARK: - Floating Panels-Style HUD

    private var hudOverlay: some View {
        VStack {
            HStack(spacing: 14) {
                Button {
                    saveProgress(immediateSync: true)
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.headline)
                        .lineLimit(1)
                    if !book.seriesTitle.isEmpty {
                        Text(book.seriesTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button {
                    showThumbnailsSheet = true
                } label: {
                    Image(systemName: "square.grid.3x3.fill")
                        .font(.headline)
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Button {
                    showSettingsPopover.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.headline)
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .popover(isPresented: $showSettingsPopover) {
                    readerSettingsPopover
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 12)

            Spacer()

            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Button {
                        hudHideTask?.cancel()
                        landOnLastPanelNext = false
                        stepBackwardHUD()
                    } label: {
                        Image(systemName: effectiveDirection == .rightToLeft ? "chevron.right" : "chevron.left")
                            .font(.headline)
                            .frame(width: 34, height: 34)
                    }
                    .disabled(currentPageIndex <= 0)

                    Slider(
                        value: Binding(
                            get: {
                                let upper = Double(max(totalPages - 1, 0))
                                return min(max(0, Double(currentPageIndex)), upper)
                            },
                            set: { newVal in
                                let clamped = min(max(0, Int(round(newVal))), max(totalPages - 1, 0))
                                if clamped != currentPageIndex {
                                    hudHideTask?.cancel()
                                    landOnLastPanelNext = false
                                    currentPageIndex = clamped
                                    verticalScrollTarget = clamped
                                    provider?.prefetch(around: clamped)
                                }
                            }
                        ),
                        in: 0...Double(max(totalPages - 1, 1)),
                        step: 1,
                        onEditingChanged: { editing in
                            if !editing {
                                saveProgress()
                            }
                        }
                    )
                    .disabled(totalPages <= 1)
                    .tint(Color.accentColor)
                    .environment(\.layoutDirection, effectiveDirection == .rightToLeft ? .rightToLeft : .leftToRight)

                    Button {
                        hudHideTask?.cancel()
                        landOnLastPanelNext = false
                        stepForwardHUD()
                    } label: {
                        Image(systemName: effectiveDirection == .rightToLeft ? "chevron.left" : "chevron.right")
                            .font(.headline)
                            .frame(width: 34, height: 34)
                    }
                    .disabled(currentPageIndex >= totalPages - 1)
                }

                HStack {
                    Text(effectiveDirection.shortLabel)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                        .foregroundStyle(Color.accentColor)

                    if settings.layout == .guidedPanels && !guidedPanels.isEmpty {
                        Button {
                            guidedShowFullPage.toggle()
                        } label: {
                            Text(guidedShowFullPage ? "Full Page" : "Panel \(guidedPanelIndex + 1)/\(guidedPanels.count)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.22), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if settings.colorFilter != .none {
                        Text(settings.colorFilter.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("Page \(currentPageIndex + 1) of \(totalPages)")
                        .font(.subheadline.monospacedDigit().weight(.semibold))

                    Spacer()

                    Text("\(Int(round(Double(currentPageIndex + 1) / Double(max(totalPages, 1)) * 100)))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 24)
            .padding(.bottom, 18)
        }
    }

    // MARK: - Quick Reader Settings Popover

    private var readerSettingsPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Reader Options")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Layout")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Layout", selection: $settings.layout) {
                        ForEach(ReadingLayout.allCases) { layout in
                            Text(layout.shortLabel).tag(layout)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(settings.isRealSeries(title: book.seriesTitle) ? "Direction (This Series)" : "Direction (This Book)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Direction", selection: Binding(
                        get: { effectiveDirection },
                        set: { newDir in
                            book.readingDirectionOverrideRaw = newDir.rawValue
                            if settings.isRealSeries(title: book.seriesTitle) {
                                settings.setDirection(newDir, forSeries: book.seriesTitle, serverID: book.serverID)
                            }
                            try? modelContext.save()
                        }
                    )) {
                        Text("Left → Right").tag(ReadingDirection.leftToRight)
                        Text("Right → Left (Manga)").tag(ReadingDirection.rightToLeft)
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Page Turn")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Page Turn", selection: $settings.pageTurnStyle) {
                        ForEach(PageTurnStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Tap Zones")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Tap Zones", selection: $settings.tapZonePreset) {
                        ForEach(TapZonePreset.allCases) { preset in
                            Text(preset.shortLabel).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Page Fit")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Page Fit", selection: $settings.pageFit) {
                        ForEach(PageFitMode.allCases) { fit in
                            Text(fit.rawValue).tag(fit)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if settings.layout == .doublePage {
                    Toggle("First Page Solo (Cover Offset)", isOn: $settings.coverPageSoloInDoubleMode)
                        .font(.subheadline)
                    Toggle("Smart Wide-Page Splash", isOn: $settings.smartWidePageDetection)
                        .font(.subheadline)
                    Toggle("Center Spine Shadow", isOn: $settings.showSpreadSpineShadow)
                        .font(.subheadline)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Color Filter")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Color Filter", selection: $settings.colorFilter) {
                        ForEach(ReaderColorFilter.allCases) { filter in
                            Text(filter.shortLabel).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Background")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        ForEach(ReaderBackground.allCases) { bg in
                            Button {
                                settings.background = bg
                            } label: {
                                Circle()
                                    .fill(bg.color)
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                settings.background == bg ? Color.accentColor : Color.gray.opacity(0.45),
                                                lineWidth: settings.background == bg ? 3 : 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "sun.min")
                        Slider(value: $screenBrightness, in: 0.05...1.0)
                            .onChange(of: screenBrightness) { _, newVal in
                                didAdjustBrightness = true
                                UIScreen.main.brightness = newVal
                            }
                        Image(systemName: "sun.max.fill")
                    }
                    .foregroundStyle(.secondary)
                }

                Divider()

                Button {
                    let targetState = !book.isCompleted
                    book.applyReadStatus(completed: targetState, credentials: credentials, modelContext: modelContext)
                    if targetState {
                        skipNextSaveOnDisappear = false
                        if totalPages > 0 { currentPageIndex = totalPages - 1 }
                    } else {
                        skipNextSaveOnDisappear = true
                        currentPageIndex = 0
                        verticalScrollTarget = 0
                    }
                } label: {
                    Label(
                        book.isCompleted ? "Marked as Read (Tap to Unread)" : "Mark Issue as Read",
                        systemImage: book.isCompleted ? "checkmark.circle.fill" : "checkmark.circle"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(book.isCompleted ? .green : .primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }
            .padding(20)
        }
        .frame(width: 360, height: 470)
    }

    private func errorStateView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.orange)
            Text("Couldn't Open Comic")
                .font(.title3.bold())
                .foregroundStyle(.white)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("Close") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Helpers

    private func openBook() async {
        hudHideTask?.cancel()
        provider = nil
        loadError = nil
        widePageIndices = []
        verticalReaderReady = false
        guidedPageImage = nil
        guidedLoadedPageIndex = nil
        guidedPanels = []
        guidedPanelIndex = 0
        guidedShowFullPage = false
        landOnLastPanelNext = false
        skipNextSaveOnDisappear = false
        currentPageIndex = min(max(0, book.currentPage), max(book.totalPages - 1, 0))
        showHUD = true
        let snapshot = ComicPageProviderFactory.BookSourceSnapshot(
            localFileURL: book.localFileURL,
            isDownloaded: book.isDownloaded,
            format: book.format,
            streamTemplateURLString: book.streamTemplateURLString,
            totalPages: book.totalPages,
            streamMaxWidth: settings.streamMaxWidth
        )
        let creds = credentials
        do {
            let loadedProvider = try await Task.detached(priority: .userInitiated) {
                try ComicPageProviderFactory.makeProvider(from: snapshot, credentials: creds)
            }.value
            self.provider = loadedProvider
            if book.totalPages != loadedProvider.pageCount {
                book.totalPages = loadedProvider.pageCount
            }
            let startPage = min(max(0, book.currentPage), max(loadedProvider.pageCount - 1, 0))
            self.currentPageIndex = startPage
            book.lastReadAt = .now
            try? modelContext.save()
            loadedProvider.prefetch(around: startPage)

            // Auto-hide HUD cleanly after 2.2s unless user tapped, opened settings, or opened thumbnails
            hudHideTask?.cancel()
            hudHideTask = Task {
                try? await Task.sleep(for: .milliseconds(2200))
                guard !Task.isCancelled else { return }
                if !showSettingsPopover && !showThumbnailsSheet && showHUD {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showHUD = false
                    }
                }
            }
        } catch {
            self.loadError = error.localizedDescription
        }
    }

    private func saveProgress(immediateSync: Bool = false) {
        // Never overwrite local or Komga read progress if the comic failed to open or is still loading.
        guard let provider, provider.pageCount > 0 else { return }
        let clampedPage = min(max(0, currentPageIndex), provider.pageCount - 1)
        book.currentPage = clampedPage
        book.lastReadAt = .now
        let completed = clampedPage >= provider.pageCount - 1
        if completed {
            book.isCompleted = true
        }
        try? modelContext.save()

        // Two-way Komga REST API progress sync
        if settings.komgaProgressSyncEnabled,
           let komgaBookID = KomgaSyncService.extractKomgaBookID(from: book),
           let origin = KomgaSyncService.extractBaseOrigin(from: book.streamTemplateURLString ?? book.downloadURLString) {
            let bookID = book.id
            let pageOneBased = clampedPage + 1
            let creds = credentials
            Task {
                await KomgaSyncService.shared.scheduleSync(
                    bookID: bookID,
                    komgaBookID: komgaBookID,
                    serverOrigin: origin,
                    pageOneBased: pageOneBased,
                    completed: completed,
                    credentials: creds,
                    immediate: immediateSync
                )
            }
        }
    }

    private func toggleHUD() {
        hudHideTask?.cancel()
        hudHideTask = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            showHUD.toggle()
        }
    }

    private func handleTapZone(_ zone: TapZone, doubleSpread: Bool) {
        if zone == .center || settings.tapZonePreset == .swipeOnly {
            toggleHUD()
            return
        }
        if settings.tapZonePreset == .tapAnywhereNext {
            stepSpreadForward(doubleSpread: doubleSpread)
            return
        }
        switch zone {
        case .center:
            toggleHUD()
        case .left:
            if effectiveDirection == .rightToLeft {
                stepSpreadForward(doubleSpread: doubleSpread)
            } else {
                stepSpreadBackward(doubleSpread: doubleSpread)
            }
        case .right:
            if effectiveDirection == .rightToLeft {
                stepSpreadBackward(doubleSpread: doubleSpread)
            } else {
                stepSpreadForward(doubleSpread: doubleSpread)
            }
        }
    }

    private func isCurrentlyLandscape() -> Bool {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = windowScene.windows.first(where: \.isKeyWindow) else {
            return UIScreen.main.bounds.width > UIScreen.main.bounds.height
        }
        return window.bounds.width > window.bounds.height
    }

    private func stepForwardHUD() {
        if settings.layout == .doublePage && isCurrentlyLandscape() {
            stepSpreadForward(doubleSpread: true)
        } else {
            stepForward(by: 1)
            verticalScrollTarget = currentPageIndex
        }
    }

    private func stepBackwardHUD() {
        if settings.layout == .doublePage && isCurrentlyLandscape() {
            stepSpreadBackward(doubleSpread: true)
        } else {
            stepBackward(by: 1)
            verticalScrollTarget = currentPageIndex
        }
    }

    private func stepSpreadForward(doubleSpread: Bool) {
        let spreads = buildSpreads(
            totalPages: totalPages,
            doubleSpread: doubleSpread,
            widePages: settings.smartWidePageDetection ? widePageIndices : []
        )
        guard let currentSpread = spreadForPage(currentPageIndex, in: spreads),
              let idx = spreads.firstIndex(of: currentSpread),
              idx + 1 < spreads.count else { return }
        let target = spreads[idx + 1].primaryIndex
        applyPageChange(to: target)
    }

    private func stepSpreadBackward(doubleSpread: Bool) {
        let spreads = buildSpreads(
            totalPages: totalPages,
            doubleSpread: doubleSpread,
            widePages: settings.smartWidePageDetection ? widePageIndices : []
        )
        guard let currentSpread = spreadForPage(currentPageIndex, in: spreads),
              let idx = spreads.firstIndex(of: currentSpread),
              idx > 0 else { return }
        let target = spreads[idx - 1].primaryIndex
        applyPageChange(to: target)
    }

    private func stepForward(by delta: Int) {
        let next = min(totalPages - 1, currentPageIndex + delta)
        if next != currentPageIndex {
            applyPageChange(to: next)
        }
    }

    private func stepBackward(by delta: Int) {
        let prev = max(0, currentPageIndex - delta)
        if prev != currentPageIndex {
            applyPageChange(to: prev)
        }
    }

    private func applyPageChange(to target: Int) {
        skipNextSaveOnDisappear = false
        if settings.pageTurnStyle == .instant {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                currentPageIndex = target
            }
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                currentPageIndex = target
            }
        }
        provider?.prefetch(around: target)
        saveProgress()
    }

    private func buildSpreads(totalPages: Int, doubleSpread: Bool, widePages: Set<Int>) -> [PageSpread] {
        guard totalPages > 0 else { return [] }
        if !doubleSpread {
            return (0..<totalPages).map { PageSpread(id: $0, primaryIndex: $0, secondaryIndex: nil) }
        }
        var result: [PageSpread] = []
        var idx = 0
        if settings.coverPageSoloInDoubleMode {
            result.append(PageSpread(id: 0, primaryIndex: 0, secondaryIndex: nil))
            idx = 1
        }
        while idx < totalPages {
            if widePages.contains(idx) {
                result.append(PageSpread(id: idx, primaryIndex: idx, secondaryIndex: nil))
                idx += 1
                continue
            }
            let next = idx + 1
            if next < totalPages && !widePages.contains(next) {
                result.append(PageSpread(id: idx, primaryIndex: idx, secondaryIndex: next))
                idx += 2
            } else {
                result.append(PageSpread(id: idx, primaryIndex: idx, secondaryIndex: nil))
                idx += 1
            }
        }
        return result
    }

    private func spreadForPage(_ page: Int, in spreads: [PageSpread]) -> PageSpread? {
        spreads.first { $0.primaryIndex == page || $0.secondaryIndex == page }
    }
}

// MARK: - Color Filter Modifier

private struct ReaderColorFilterModifier: ViewModifier {
    let filter: ReaderColorFilter

    func body(content: Content) -> some View {
        switch filter {
        case .none:
            content
        case .warmPaper:
            content
                .colorMultiply(Color(red: 1.0, green: 0.94, blue: 0.84))
        case .invert:
            content
                .colorInvert()
        case .highContrast:
            content
                .contrast(1.18)
                .saturation(1.08)
        }
    }
}

// MARK: - Async Spread Loader Cell (with Smart Wide-Page Splash Detection)

private struct SpreadPageLoaderView: View {
    let provider: ComicPageProvider
    let spread: PageSpread
    let direction: ReadingDirection
    let pageFit: PageFitMode
    let showSpineShadow: Bool
    let background: ReaderBackground
    let onDetectWidePage: (Int) -> Void
    let onTapZone: (TapZone) -> Void

    @State private var primaryImage: UIImage?
    @State private var secondaryImage: UIImage?

    private func isWide(_ image: UIImage) -> Bool {
        image.size.height > 0 && (image.size.width / image.size.height) > 1.15
    }

    var body: some View {
        ZStack {
            if primaryImage == nil {
                ProgressView()
                    .tint(background.isLight ? .gray : .white)
            } else {
                let leftImg: UIImage? = {
                    if let secondaryImage {
                        return direction == .rightToLeft ? secondaryImage : primaryImage
                    }
                    return primaryImage
                }()
                let rightImg: UIImage? = {
                    if let secondaryImage {
                        return direction == .rightToLeft ? primaryImage : secondaryImage
                    }
                    return nil
                }()

                ZoomableSpreadView(
                    spreadKey: "\(spread.primaryIndex)-\(spread.secondaryIndex ?? -1)",
                    leftImage: leftImg,
                    rightImage: rightImg,
                    pageFit: pageFit,
                    backgroundColor: background.uiColor,
                    onTapZone: onTapZone
                )
                .overlay {
                    if showSpineShadow && rightImg != nil {
                        LinearGradient(
                            colors: [
                                .clear,
                                .black.opacity(0.10),
                                .black.opacity(0.32),
                                .black.opacity(0.10),
                                .clear
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 28)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .task(id: spread) {
            let first = await provider.pageImage(at: spread.primaryIndex)
            guard !Task.isCancelled else { return }
            primaryImage = first
            if let first, isWide(first) {
                onDetectWidePage(spread.primaryIndex)
            }
            if let sec = spread.secondaryIndex {
                let second = await provider.pageImage(at: sec)
                guard !Task.isCancelled else { return }
                secondaryImage = second
                if let second, isWide(second) {
                    onDetectWidePage(sec)
                }
            } else {
                secondaryImage = nil
            }
        }
    }
}

// MARK: - Vertical Page Cell

private struct VerticalPageCell: View {
    let provider: ComicPageProvider
    let index: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.04))
                    .frame(height: 600)
                    .overlay(ProgressView().tint(.white))
            }
        }
        .task(id: index) {
            if image == nil {
                image = await provider.pageImage(at: index)
            }
        }
    }
}

// MARK: - Page Thumbnails Jump Sheet

struct PageThumbnailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let provider: ComicPageProvider
    let currentPage: Int
    let onSelectPage: (Int) -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 14)], spacing: 18) {
                        ForEach(0..<provider.pageCount, id: \.self) { index in
                            Button {
                                onSelectPage(index)
                            } label: {
                                ThumbnailCell(provider: provider, index: index, isCurrent: index == currentPage)
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(20)
                }
                .onAppear {
                    proxy.scrollTo(currentPage, anchor: .center)
                }
            }
            .navigationTitle("Pages (\(provider.pageCount))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ThumbnailCell: View {
    let provider: ComicPageProvider
    let index: Int
    let isCurrent: Bool
    @State private var thumb: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .aspectRatio(0.67, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isCurrent ? Color.accentColor : Color.white.opacity(0.1), lineWidth: isCurrent ? 3 : 1)
            )

            Text("\(index + 1)")
                .font(.caption.monospacedDigit().weight(isCurrent ? .bold : .regular))
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
        }
        .task(id: index) {
            if thumb == nil {
                thumb = await provider.thumbnailImage(at: index, maxPixelSize: 260)
            }
        }
    }
}
