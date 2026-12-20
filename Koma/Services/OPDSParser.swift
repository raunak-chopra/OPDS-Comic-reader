import Foundation

struct OPDSLink: Hashable, Sendable {
    let href: String
    let rel: String
    let type: String
    let title: String?
    let pseCount: Int?
    let pseLastRead: Int?

    func resolvedURL(relativeTo baseURL: URL) -> URL? {
        URL(string: href, relativeTo: baseURL)?.absoluteURL
    }

    /// Resolves relative OPDS URI templates (containing `{pageNumber}`, `{maxWidth}`, `{searchTerms}`)
    /// without letting Foundation's `URL(string:)` fail or percent-encode the `{...}` braces.
    func resolvedTemplateString(relativeTo baseURL: URL) -> String? {
        guard !href.isEmpty else { return nil }
        let safeHref = href
            .replacingOccurrences(of: "{", with: "__KOMA_LBRACE__")
            .replacingOccurrences(of: "}", with: "__KOMA_RBRACE__")
        guard let resolved = URL(string: safeHref, relativeTo: baseURL)?.absoluteString else {
            return nil
        }
        return resolved
            .replacingOccurrences(of: "__KOMA_LBRACE__", with: "{")
            .replacingOccurrences(of: "__KOMA_RBRACE__", with: "}")
    }
}

struct OPDSEntry: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let summary: String
    let author: String
    let updated: String?
    let links: [OPDSLink]

    var navigationLink: OPDSLink? {
        let excludedRels: Set<String> = ["self", "start", "up", "next", "previous", "prev", "search"]
        return links.first { link in
            link.type.contains("application/atom+xml") && !excludedRels.contains(link.rel)
        }
    }

    var acquisitionLink: OPDSLink? {
        links.first { link in
            link.rel.hasPrefix("http://opds-spec.org/acquisition") &&
            !link.type.contains("application/atom+xml")
        }
    }

    var pageStreamLink: OPDSLink? {
        links.first { link in
            link.rel == "http://vaemendis.net/opds-pse/stream"
        }
    }

    var thumbnailLink: OPDSLink? {
        links.first { $0.rel == "http://opds-spec.org/image/thumbnail" }
            ?? links.first { $0.rel == "http://opds-spec.org/image" }
    }

    var fullImageLink: OPDSLink? {
        links.first { $0.rel == "http://opds-spec.org/image" }
            ?? links.first { $0.rel == "http://opds-spec.org/image/thumbnail" }
    }

    var isBook: Bool {
        acquisitionLink != nil || pageStreamLink != nil
    }

    var pageCount: Int? {
        pageStreamLink?.pseCount
    }

    var lastReadPage: Int? {
        pageStreamLink?.pseLastRead
    }

    var detectedFormat: ComicFormat {
        guard let acq = acquisitionLink else {
            return pageStreamLink != nil ? .stream : .unknown
        }
        let mime = acq.type.lowercased()
        let hrefLower = acq.href.lowercased()
        if mime.contains("cbz") || mime.contains("zip") || hrefLower.hasSuffix(".cbz") || hrefLower.hasSuffix(".zip") {
            return .cbz
        }
        if mime.contains("cbr") || mime.contains("rar") || hrefLower.hasSuffix(".cbr") || hrefLower.hasSuffix(".rar") {
            return .cbr
        }
        return .cbz
    }
}

struct OPDSFeed: Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let baseURL: URL
    let links: [OPDSLink]
    let entries: [OPDSEntry]

    var nextPageURL: URL? {
        links.first { $0.rel == "next" }?.resolvedURL(relativeTo: baseURL)
    }

    var searchLink: OPDSLink? {
        links.first { $0.rel == "search" }
    }

    var isAcquisitionFeed: Bool {
        entries.contains { $0.isBook }
    }
}

final class OPDSXMLParser: NSObject, XMLParserDelegate {
    private let baseURL: URL

    private var feedID = ""
    private var feedTitle = ""
    private var feedSubtitle: String?
    private var feedLinks: [OPDSLink] = []
    private var entries: [OPDSEntry] = []

    private var inEntry = false
    private var inAuthor = false
    private var currentElement = ""
    private var currentText = ""

    private var entryID = ""
    private var entryTitle = ""
    private var entrySummary = ""
    private var entryAuthor = ""
    private var entryUpdated: String?
    private var entryLinks: [OPDSLink] = []

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    func parse(data: Data) throws -> OPDSFeed {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            throw parser.parserError ?? NSError(
                domain: "OPDSXMLParser",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to parse OPDS XML feed."]
            )
        }
        return OPDSFeed(
            id: feedID,
            title: feedTitle.isEmpty ? "Catalog" : feedTitle,
            subtitle: feedSubtitle,
            baseURL: baseURL,
            links: feedLinks,
            entries: entries
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = elementName.components(separatedBy: ":").last ?? elementName
        currentElement = localName
        currentText = ""

        if localName == "entry" {
            inEntry = true
            inAuthor = false
            entryID = ""
            entryTitle = ""
            entrySummary = ""
            entryAuthor = ""
            entryUpdated = nil
            entryLinks = []
        } else if localName == "author" && inEntry {
            inAuthor = true
        } else if localName == "link" {
            let href = attributeDict["href"] ?? ""
            let rel = attributeDict["rel"] ?? ""
            let type = attributeDict["type"] ?? ""
            let title = attributeDict["title"]
            let pseCount = attributeDict["pse:count"].flatMap(Int.init)
            let pseLastRead = attributeDict["pse:lastRead"].flatMap(Int.init)
            let link = OPDSLink(
                href: href,
                rel: rel,
                type: type,
                title: title,
                pseCount: pseCount,
                pseLastRead: pseLastRead
            )
            if localName == "author" {
            inAuthor = false
            currentText = ""
            return
        }

        if inEntry {
                entryLinks.append(link)
            } else {
                feedLinks.append(link)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let localName = elementName.components(separatedBy: ":").last ?? elementName
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if localName == "author" {
            inAuthor = false
            currentText = ""
            return
        }

        if inEntry {
            if inAuthor {
                if localName == "name" && !trimmed.isEmpty {
                    entryAuthor = entryAuthor.isEmpty ? trimmed : "\(entryAuthor), \(trimmed)"
                } else if localName == "author" {
                    inAuthor = false
                }
            } else {
                switch localName {
                case "id":
                    entryID = trimmed
                case "title":
                    entryTitle = trimmed
                case "summary", "content":
                    if entrySummary.isEmpty && !trimmed.isEmpty {
                        entrySummary = Self.stripHTML(trimmed)
                    }
                case "updated":
                    entryUpdated = trimmed
                case "entry":
                    let finalID = entryID.isEmpty ? UUID().uuidString : entryID
                    entries.append(
                        OPDSEntry(
                            id: finalID,
                            title: entryTitle.isEmpty ? "Untitled" : entryTitle,
                            summary: entrySummary,
                            author: entryAuthor,
                            updated: entryUpdated,
                            links: entryLinks
                        )
                    )
                    inEntry = false
                default:
                    break
                }
            }
        } else {
            switch localName {
            case "id":
                feedID = trimmed
            case "title":
                if feedTitle.isEmpty { feedTitle = trimmed }
            case "subtitle":
                feedSubtitle = trimmed
            default:
                break
            }
        }
        currentText = ""
    }

    private static func stripHTML(_ input: String) -> String {
        input.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
