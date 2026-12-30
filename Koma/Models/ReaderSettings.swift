import Foundation
import SwiftUI

enum ReadingDirection: String, Codable, CaseIterable, Identifiable {
    case leftToRight = "Left to Right"
    case rightToLeft = "Right to Left (Manga)"

    var id: String { rawValue }
    var shortLabel: String {
        self == .leftToRight ? "LTR" : "RTL"
    }
}

enum ReadingLayout: String, Codable, CaseIterable, Identifiable {
    case singlePage = "Single Page"
    case doublePage = "Double Page (Landscape)"
    case guidedPanels = "Guided View"
    case verticalScroll = "Vertical Scroll"

    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .singlePage: return "Single"
        case .doublePage: return "Spread"
        case .guidedPanels: return "Panels"
        case .verticalScroll: return "Scroll"
        }
    }
    var iconName: String {
        switch self {
        case .singlePage: return "doc"
        case .doublePage: return "book"
        case .guidedPanels: return "rectangle.grid.2x2"
        case .verticalScroll: return "scroll"
        }
    }
}

enum PageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case slide = "Slide"
    case instant = "Instant"

    var id: String { rawValue }
}

enum TapZonePreset: String, Codable, CaseIterable, Identifiable {
    case standard = "Standard"
    case tapAnywhereNext = "Tap Anywhere Next"
    case swipeOnly = "Swipe Only"

    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .standard: return "Standard"
        case .tapAnywhereNext: return "Next"
        case .swipeOnly: return "Swipe"
        }
    }
}

enum PageFitMode: String, Codable, CaseIterable, Identifiable {
    case fitScreen = "Fit Screen"
    case fitWidth = "Fit Width"

    var id: String { rawValue }
}

enum ReaderColorFilter: String, Codable, CaseIterable, Identifiable {
    case none = "Original"
    case warmPaper = "Warm Paper"
    case invert = "Night Invert"
    case highContrast = "High Contrast"

    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .none: return "Off"
        case .warmPaper: return "Warm"
        case .invert: return "Invert"
        case .highContrast: return "Contrast"
        }
    }
    var iconName: String {
        switch self {
        case .none: return "circle.lefthalf.filled"
        case .warmPaper: return "sun.haze.fill"
        case .invert: return "moon.fill"
        case .highContrast: return "circle.righthalf.filled"
        }
    }
}

enum ReaderBackground: String, Codable, CaseIterable, Identifiable {
    case pureBlack = "Pure Black"
    case charcoal = "Charcoal"
    case warmPaper = "Warm Paper"
    case white = "White"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .pureBlack: return .black
        case .charcoal: return Color(red: 0.09, green: 0.09, blue: 0.10)
        case .warmPaper: return Color(red: 0.96, green: 0.94, blue: 0.89)
        case .white: return .white
        }
    }

    var uiColor: UIColor {
        UIColor(color)
    }

    var isLight: Bool {
        self == .warmPaper || self == .white
    }
}

enum GridDensity: String, Codable, CaseIterable, Identifiable {
    case compact = "Compact"
    case comfortable = "Comfortable"
    case large = "Large"

    var id: String { rawValue }

    var minItemWidth: CGFloat {
        switch self {
        case .compact: return 130
        case .comfortable: return 165
        case .large: return 210
        }
    }
}

@Observable
final class ReaderSettings {
    static let shared = ReaderSettings()

    private let defaults = UserDefaults.standard

    var direction: ReadingDirection {
        didSet { defaults.set(direction.rawValue, forKey: "reader.direction") }
    }
    var layout: ReadingLayout {
        didSet { defaults.set(layout.rawValue, forKey: "reader.layout") }
    }
    var pageTurnStyle: PageTurnStyle {
        didSet { defaults.set(pageTurnStyle.rawValue, forKey: "reader.pageTurnStyle") }
    }
    var tapZonePreset: TapZonePreset {
        didSet { defaults.set(tapZonePreset.rawValue, forKey: "reader.tapZonePreset") }
    }
    var showSpreadSpineShadow: Bool {
        didSet { defaults.set(showSpreadSpineShadow, forKey: "reader.spreadSpineShadow") }
    }
    var pageFit: PageFitMode {
        didSet { defaults.set(pageFit.rawValue, forKey: "reader.pageFit") }
    }
    var colorFilter: ReaderColorFilter {
        didSet { defaults.set(colorFilter.rawValue, forKey: "reader.colorFilter") }
    }
    var background: ReaderBackground {
        didSet { defaults.set(background.rawValue, forKey: "reader.background") }
    }
    var coverPageSoloInDoubleMode: Bool {
        didSet { defaults.set(coverPageSoloInDoubleMode, forKey: "reader.coverSolo") }
    }
    var smartWidePageDetection: Bool {
        didSet { defaults.set(smartWidePageDetection, forKey: "reader.smartWidePage") }
    }
    var showPageNumberOverlay: Bool {
        didSet { defaults.set(showPageNumberOverlay, forKey: "reader.showPageOverlay") }
    }
    var groupLibraryBySeries: Bool {
        didSet { defaults.set(groupLibraryBySeries, forKey: "library.groupBySeries") }
    }
    var gridDensity: GridDensity {
        didSet { defaults.set(gridDensity.rawValue, forKey: "library.gridDensity") }
    }
    var streamMaxWidth: Int {
        didSet { defaults.set(streamMaxWidth, forKey: "opds.streamMaxWidth") }
    }
    var komgaProgressSyncEnabled: Bool {
        didSet { defaults.set(komgaProgressSyncEnabled, forKey: "komga.progressSync") }
    }

    /// Per-series LTR/RTL overrides persisted in UserDefaults so setting a manga series to RTL once applies to all volumes.
    private var seriesDirections: [String: String] {
        didSet { defaults.set(seriesDirections, forKey: "reader.seriesDirections") }
    }

    private static let genericShelfTitles: Set<String> = [
        "on deck", "keep reading", "latest books", "recently added",
        "all books", "search results", "singles", "unread books", "completed"
    ]

    private static func seriesKey(title: String, serverID: UUID?) -> String? {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty, !genericShelfTitles.contains(cleaned) else { return nil }
        return "\(serverID?.uuidString ?? "local")::\(cleaned)"
    }

    func isRealSeries(title: String) -> Bool {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !cleaned.isEmpty && !Self.genericShelfTitles.contains(cleaned)
    }

    func directionOverride(forSeries title: String, serverID: UUID?) -> ReadingDirection? {
        guard let key = Self.seriesKey(title: title, serverID: serverID),
              let raw = seriesDirections[key] else { return nil }
        return ReadingDirection(rawValue: raw)
    }

    func setDirection(_ direction: ReadingDirection, forSeries title: String, serverID: UUID?) {
        guard let key = Self.seriesKey(title: title, serverID: serverID) else { return }
        seriesDirections[key] = direction.rawValue
    }

    private init() {
        self.direction = ReadingDirection(rawValue: defaults.string(forKey: "reader.direction") ?? "") ?? .leftToRight
        self.layout = ReadingLayout(rawValue: defaults.string(forKey: "reader.layout") ?? "") ?? .doublePage
        self.pageTurnStyle = PageTurnStyle(rawValue: defaults.string(forKey: "reader.pageTurnStyle") ?? "") ?? .slide
        self.tapZonePreset = TapZonePreset(rawValue: defaults.string(forKey: "reader.tapZonePreset") ?? "") ?? .standard
        self.showSpreadSpineShadow = defaults.object(forKey: "reader.spreadSpineShadow") as? Bool ?? true
        self.pageFit = PageFitMode(rawValue: defaults.string(forKey: "reader.pageFit") ?? "") ?? .fitScreen
        self.colorFilter = ReaderColorFilter(rawValue: defaults.string(forKey: "reader.colorFilter") ?? "") ?? .none
        self.background = ReaderBackground(rawValue: defaults.string(forKey: "reader.background") ?? "") ?? .pureBlack
        self.coverPageSoloInDoubleMode = defaults.object(forKey: "reader.coverSolo") as? Bool ?? true
        self.smartWidePageDetection = defaults.object(forKey: "reader.smartWidePage") as? Bool ?? true
        self.showPageNumberOverlay = defaults.object(forKey: "reader.showPageOverlay") as? Bool ?? false
        self.groupLibraryBySeries = defaults.object(forKey: "library.groupBySeries") as? Bool ?? true
        self.gridDensity = GridDensity(rawValue: defaults.string(forKey: "library.gridDensity") ?? "") ?? .comfortable
        let savedWidth = defaults.integer(forKey: "opds.streamMaxWidth")
        self.streamMaxWidth = savedWidth > 0 ? savedWidth : 2048
        self.komgaProgressSyncEnabled = defaults.object(forKey: "komga.progressSync") as? Bool ?? true
        self.seriesDirections = defaults.dictionary(forKey: "reader.seriesDirections") as? [String: String] ?? [:]
    }
}
